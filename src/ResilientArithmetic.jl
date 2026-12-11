# ═══════════════════════════════════════════════════════════════════════════
#  ResilientArithmetic — camada numérica resiliente (R* = λ_adapt / λ_damage)
#  Implementação testável do modelo descrito em "Linguagem segura.md".
#
#  Contrato (verificado em test/runtests.jl):
#    · após CADA operação:  isfinite(payload), λ_damage > 0, r_star(C) > 1
#    · λ_adapt nunca cresce (mínimo entre operandos)
# ═══════════════════════════════════════════════════════════════════════════
module ResilientArithmetic

export ResilientNum, r_star, funcao_feedback, mitigar_colapso,
       LANDAUER_ENERGY, K_NORM, α, γ

# ── Constantes normalizadas (Nota de Unidades do documento) ─────────────────
# λ_damage / λ_adapt são ADIMENSIONAIS: κ converte joules → unidades do
# compilador, deixando E_L = O(1). α e γ são parâmetros de projeto.
const k_B           = 1.380649e-23        # J/K
const T             = 298.15              # K (25 °C)
const LANDAUER_ENERGY = k_B * T * log(2)  # ≈ 2.87e-21 J por bit destruído
const K_NORM        = 1e20                # κ: 1 J ≈ 1e20 unidades entópicas
const α             = 2.5                 # Φ_max = 1 + e^α ≈ 13.18
const γ             = 0.5                 # escala adimensional de E_canc
const MERC_EPS      = 1e-15               # regularização de singularidades
const MITIG_MAX_IT  = 10_000              # teto de segurança do loop de mitigação

# ── Tipo resiliente ─────────────────────────────────────────────────────────
"""
    ResilientNum{T<:AbstractFloat}

Quádrupla ⟨payload, origin_track(ω), λ_damage, λ_adapt⟩.
`λ_damage` acumula entropia/degradação; `λ_adapt` é a margem de redundância.
"""
struct ResilientNum{T<:AbstractFloat} <: Number
    payload::T            # valor numérico útil (IEEE 754)
    origin_track::UInt64  # resíduo de origem ω
    λ_damage::Float64     # acumulador de degradação (> 0 sempre)
    λ_adapt::Float64      # capacidade adaptativa (nunca cresce)
end

"""
    r_star(n) -> Float64

Índice de resiliência `R* = λ_adapt / λ_damage`. Estável sse `R* > 1`.
"""
r_star(n::ResilientNum) = n.λ_adapt / n.λ_damage

"""
    funcao_feedback(λ_a_sum, λ_d_sum) -> Float64

Multiplicador não-linear Φ(R*) = 1 + exp(-α(R*_prev - 1)).
Amplifica o dano conforme o sistema perde estabilidade (Φ ∈ (1, 1+e^α]).
"""
function funcao_feedback(λ_a_sum::Real, λ_d_sum::Real)
    λ_d_sum > 0 || throw(DomainError(λ_d_sum, "λ_damage somado deve ser positivo"))
    R_prev = λ_a_sum / λ_d_sum
    return 1.0 + exp(-α * (R_prev - 1.0))
end

# ── Mitigação homeostática (gatilho R* ≤ 1) ─────────────────────────────────
"""
    mitigar_colapso(v, omega, ld, la; max_iter) -> ResilientNum

Contração iterativa de `ld` até restaurar `R* > 1`:

    ψ = min( 1/(1+ln(1+ω%1000)),  ψ_max ),   ψ_max = 1/(2(1+e^α))

O **clamp ψ_max** faz valer a condição de Lyapunov `ψ·Φ_max ≤ 1/2 < 1` para
QUALQUER ω (o resíduo vem do XOR/modular e não é escolhível). O piso térmico
ε = κ·k_BTln2·1e-2 ≈ 0.0029 evita `λ_d = 0` e é ≪ λ_a,min ≥ 1, não anulando
a contração (ponto fixo ε/(1-ψ) ≈ 0.0076).
"""
function mitigar_colapso(v::T, omega::UInt64, ld::Float64, la::Float64;
                         max_iter::Int = MITIG_MAX_IT) where {T<:AbstractFloat}
    ld > 0 || throw(DomainError(ld, "λ_damage deve ser positivo"))
    ψ_max = 0.5 / (1.0 + exp(α))                          # limite de Lyapunov
    ω_term = 1.0 / (1.0 + log(1.0 + float(omega % 1000))) # ψ natural do resíduo
    ψ = min(ω_term, ψ_max)
    ε = LANDAUER_ENERGY * K_NORM * 1e-2                   # piso térmico ≈ 0.0029

    ld_c = ld
    for _ in 1:max_iter
        (la > 0 && la / ld_c > 1.0) && break   # R* > 1: de volta ao atrator K
        ld_c = ld_c * ψ + ε
    end
    return ResilientNum{T}(v, omega, ld_c, la)
end

# ── Avaliação pós-operção: mitiga se R* ≤ 1 ─────────────────────────────────
@inline function _finish(C::ResilientNum{T}) where {T<:AbstractFloat}
    return r_star(C) <= 1.0 ? mitigar_colapso(C.payload, C.origin_track,
                                              C.λ_damage, C.λ_adapt) : C
end

@inline _er(a, b, c) = Float64(abs(big(a) + big(b) - big(c)))  # E_R genérico

# ── Operadores aritméticos ──────────────────────────────────────────────────
import Base: +, -, *, /

"""
Soma: E_L ≈ 0.287 (κ·k_BTln2), ω evolui por XOR.
"""
function +(A::ResilientNum{T}, B::ResilientNum{T}) where {T<:AbstractFloat}
    v_c    = A.payload + B.payload
    E_R    = _er(A.payload, B.payload, v_c)
    E_L    = LANDAUER_ENERGY * K_NORM
    Φ      = funcao_feedback(A.λ_adapt + B.λ_adapt, A.λ_damage + B.λ_damage)
    ld_c   = (A.λ_damage + B.λ_damage + E_R + E_L) * Φ
    la_c   = min(A.λ_adapt, B.λ_adapt)
    omega_c = A.origin_track ⊻ B.origin_track
    return _finish(ResilientNum{T}(v_c, omega_c, ld_c, la_c))
end

"""
Subtração: penalização por cancelamento catastrófico

    E_canc = γ · |v_A + v_B| / (|v_A - v_B| + ε)

que cresce assintoticamente quando v_A ≈ v_B (destruição dos bits
significativos). ω evolui por trança: `ω_A XOR ¬ω_B`.
"""
function -(A::ResilientNum{T}, B::ResilientNum{T}) where {T<:AbstractFloat}
    v_c     = A.payload - B.payload
    E_R     = _er(A.payload, -B.payload, v_c)
    E_canc  = γ * abs(A.payload + B.payload) / (abs(v_c) + MERC_EPS)
    E_L     = LANDAUER_ENERGY * K_NORM
    Φ       = funcao_feedback(A.λ_adapt + B.λ_adapt, A.λ_damage + B.λ_damage)
    ld_c    = (A.λ_damage + B.λ_damage + E_R + E_canc + E_L) * Φ
    la_c    = min(A.λ_adapt, B.λ_adapt)
    omega_c = A.origin_track ⊻ ~B.origin_track
    return _finish(ResilientNum{T}(v_c, omega_c, ld_c, la_c))
end

"""
Multiplicação: destrói mais estados lógicos → E_L = 2κ·k_BTln2.
ω acumula geometricamente (soma UInt64 com wrap-around).
"""
function *(A::ResilientNum{T}, B::ResilientNum{T}) where {T<:AbstractFloat}
    v_c     = A.payload * B.payload
    E_R     = _er(A.payload, B.payload, v_c)
    E_L     = 2.0 * LANDAUER_ENERGY * K_NORM
    Φ       = funcao_feedback(A.λ_adapt + B.λ_adapt, A.λ_damage + B.λ_damage)
    ld_c    = (A.λ_damage + B.λ_damage + E_R + E_L) * Φ
    la_c    = min(A.λ_adapt, B.λ_adapt)
    omega_c = A.origin_track + B.origin_track          # wrap-around (UInt64)
    return _finish(ResilientNum{T}(v_c, omega_c, ld_c, la_c))
end

"""
Divisão: amplificação assimétrica do dano

    λ_d,C = ( λ_d,A/(|v_B|+ε) + λ_d,B·|v_C| + E_R + 3κ·k_BTln2 ) · Φ

Correção sobre o original: `sign(0) == 0` em Julia faria `denominador = 0`
(payload Inf) — agora usa `±ε` por sinal, preservando a singularidade sem
estourar. ω evolui multiplicativamente mód 2⁶⁴ (inversível).
"""
function /(A::ResilientNum{T}, B::ResilientNum{T}) where {T<:AbstractFloat}
    denominador = abs(B.payload) < MERC_EPS ? (B.payload < 0 ? -MERC_EPS : MERC_EPS) :
                                               B.payload
    v_c     = A.payload / denominador
    E_R     = Float64(abs(big(A.payload) / big(denominador) - big(v_c)))
    E_L     = 3.0 * LANDAUER_ENERGY * K_NORM
    Φ       = funcao_feedback(A.λ_adapt + B.λ_adapt, A.λ_damage + B.λ_damage)
    ld_base = (A.λ_damage / (abs(B.payload) + MERC_EPS)) + (B.λ_damage * abs(v_c))
    ld_c    = (ld_base + E_R + E_L) * Φ
    la_c    = min(A.λ_adapt, B.λ_adapt)
    ω_B     = big(B.origin_track | 0x01)               # força ímpar: inversível
    omega_c = UInt64(mod(big(A.origin_track) * invmod(ω_B, big(2)^64), big(2)^64))
    return _finish(ResilientNum{T}(v_c, omega_c, ld_c, la_c))
end

end # module
