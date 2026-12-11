# ═══════════════════════════════════════════════════════════════════════════
#  Testes — ResilientArithmetic
#  Cada testset corresponde a uma afirmação de "Linguagem segura.md"
#  (tabela de evidências em README.md).
# ═══════════════════════════════════════════════════════════════════════════
using Test
using Random
using ResilientArithmetic

const RA = ResilientArithmetic

"Construtor conveniente: ⟨payload, ω, λ_damage=1.0, λ_adapt=10.0⟩"
mk(v, ω; ld = 1.0, la = 10.0, T = Float64) =
    ResilientNum{T}(T(v), UInt64(ω), Float64(ld), Float64(la))

"Contrato central: resultado de qualquer operação é restaurado (R* > 1)."
function check_contract(n::ResilientNum, la_min::Float64)
    @test isfinite(n.payload)
    @test isfinite(n.λ_damage) && n.λ_damage > 0
    @test n.λ_adapt >= la_min - 1e-12          # min() nunca cresce
    @test n.λ_damage < n.λ_adapt               # ⇔ R* > 1 (pós-mitigação)
    @test r_star(n) > 1
end

# ── 1. Fundamentos ──────────────────────────────────────────────────────────
@testset "R* e construção base" begin
    x = mk(1.5, 0x1a2b3c4d, ld = 1.0, la = 10.0)
    @test r_star(x) == 10.0
    @test x.origin_track == UInt64(0x1a2b3c4d)
    @test x isa Number
    # Φ: R*_prev = 1 → Φ = 2; R*_prev ≫ 1 → Φ → 1; R*_prev → 0 → 1+e^α
    @test funcao_feedback(1.0, 1.0) ≈ 2.0
    @test funcao_feedback(1e6, 1.0) ≈ 1.0 atol = 1e-9
    @test funcao_feedback(1.0, 1e6) ≈ 1 + exp(RA.α) rtol = 1e-5
    @test_throws DomainError funcao_feedback(1.0, 0.0)
end

# ── 2. Soma estável em cadeia (Seção "Aritmética Resiliente") ──────────────
@testset "soma encadeada mantém o contrato" begin
    acc = mk(0.0, 0x1111, ld = 1.0, la = 100.0)
    for i in 1:200
        acc = acc + mk(0.5, 0x2222, ld = 1.0, la = 100.0)
        check_contract(acc, 100.0)
    end
    @test acc.payload ≈ 100.0 atol = 1e-9
end

# ── 3. Subtração: cancelamento catastrófico (Seção "Subtração") ─────────────
@testset "cancelamento catastrófico dispara E_canc e mitiga" begin
    a = mk(1.0000001, 0xfafb, ld = 1.0, la = 15.0)
    b = mk(1.0000000, 0xfcfd, ld = 1.0, la = 15.0)
    s = a - b
    @test s.payload ≈ 1.0e-7 atol = 1e-14          # valor correto da subtração
    check_contract(s, 15.0)
    # sem E_canc, ld seria ≈ 2 + E_R + Φ ≈ dezenas; com E_canc ≈ 1e7 o
    # gatilho dispara — a mitigação devolve R* > 1 (prova: Lema 1)
    @test s.λ_damage < 15.0
    # subtração de valores iguais: payload exatamente 0, sem NaN/Inf
    z = a - mk(1.0000001, 0x0001, ld = 1.0, la = 15.0)
    @test z.payload == 0.0
    check_contract(z, 15.0)
end

# ── 4. Divisão: singularidade e amplificação assimétrica ────────────────────
@testset "divisão por magnitude decrescente e por zero" begin
    a = mk(1.0000001, 0xfafb, ld = 1.0, la = 15.0)
    d = mk(0.01, 0xfefe, ld = 1.2, la = 15.0)
    loop = a
    for i in 1:4
        loop = loop / d
        check_contract(loop, 15.0)
    end
    @test loop.payload ≈ 1.0000001e8 rtol = 1e-6   # ×100⁴ (4 divisões)
    # correção do bug: sign(0) == 0 dava denominador 0 → payload Inf
    z = a / mk(0.0, 0x0002, ld = 1.0, la = 15.0)
    @test isfinite(z.payload)
    @test abs(z.payload) == 1.0000001 / RA.MERC_EPS
    check_contract(z, 15.0)
    # denominador negativo próximo de zero preserva o sinal
    zn = a / mk(-1e-18, 0x0003, ld = 1.0, la = 15.0)
    @test zn.payload < 0 && isfinite(zn.payload)
    check_contract(zn, 15.0)
end

# ── 5. Cadeia de multiplicações do documento (12 iterações) ────────────────
@testset "loop de multiplicação (estresse) nunca colapsa" begin
    estado = mk(1.5, 0x1a2b3c4d, ld = 1.0, la = 10.0)
    y = mk(1.05, 0x5e6f7a8b, ld = 1.0, la = 10.0)
    triggers = 0
    for i in 1:12
        (r_star(estado) <= 1) && (triggers += 1)   # não deve acontecer: já restaurado
        estado = estado * y
        check_contract(estado, 10.0)
    end
    @test estado.payload ≈ 1.5 * 1.05^12 rtol = 1e-12
    @test triggers == 0                            # nunca entrega R* ≤ 1 ao chamador
    # 12 operações × E_L(×2) ≈ 6.9 de entropia bruta > λ_a=10 → a mitigação
    # precisou atuar pelo menos uma vez (senão ld ≥ la teria estourado)
    @test estado.λ_damage < 10.0
end

# ── 6. Propriedade aleatória (2000 operações, seed fixa) ────────────────────
@testset "propriedade global: R* nunca diverge para zero" begin
    rng = MersenneTwister(20261210)
    ops = (+, -, *, /)
    pool = [mk(0.1 + 10rand(rng), rand(rng, UInt64);
               ld = 0.5 + 5rand(rng), la = 5 + 95rand(rng)) for _ in 1:8]
    la_min = minimum(p.λ_adapt for p in pool)
    n_ops = 0
    attempts = 0
    while n_ops < 2000 && attempts < 40_000
        attempts += 1
        A = pool[rand(rng, 1:8)]
        B = pool[rand(rng, 1:8)]
        f = ops[rand(rng, 1:4)]
        # Overflow de payload é comportamento IEEE 754 (fora do contrato R*);
        # nesse caso recria a variável e tenta outra operação.
        if !isfinite(f(A.payload, B.payload))
            pool[rand(rng, 1:8)] = mk(0.1 + 10rand(rng), rand(rng, UInt64);
                                      ld = 0.5 + 5rand(rng),
                                      la = la_min + (100 - la_min) * rand(rng))
            continue
        end
        C = try
            f(A, B)
        catch e
            @test e isa DomainError   # só erro admitido: λ_d ≤ 0 (não ocorre)
            continue
        end
        n_ops += 1
        check_contract(C, la_min)
        # λ_damage sempre limitado por λ_adapt (pico ≤ (λ_a+E_max)·Φ_max)
        @test C.λ_damage < C.λ_adapt * (1 + exp(RA.α)) + 1.0
        pool[rand(rng, 1:8)] = C                          # evolução do pool
    end
    @test n_ops == 2000                                   # 2000 ops verificadas
end

# ── 7. Mitigação direta no pior caso (ω ≡ 0) ────────────────────────────────
@testset "mitigar_colapso: pior caso ω=0 e dano extremo" begin
    # ω % 1000 == 0 → ω_term = 1 → só o clamp ψ_max salva (Lyapunov)
    n = mitigar_colapso(2.0, UInt64(0), 1e12, 15.0)
    @test n.λ_damage < 15.0
    @test r_star(n) > 1
    @test isfinite(n.λ_damage) && n.λ_damage > 0
    # dano extremo converge dentro do teto de iterações
    n2 = mitigar_colapso(1.0, UInt64(0), 1e300, 10.0)
    @test n2.λ_damage < 10.0
    # la ≤ 0 é impossível de restaurar: não deve travar (teto respeitado)
    n3 = mitigar_colapso(1.0, UInt64(0), 100.0, 0.0; max_iter = 50)
    @test n3 isa ResilientNum{Float64}
    @test_throws DomainError mitigar_colapso(1.0, UInt64(0), -1.0, 10.0)
end

# ── 8. Precisão simples (Float32) ───────────────────────────────────────────
@testset "operadores em Float32" begin
    a = mk(1.5f0, 0x11, ld = 1.0, la = 10.0, T = Float32)
    b = mk(1.05f0, 0x22, ld = 1.0, la = 10.0, T = Float32)
    for C in (a + b, a - b, a * b, a / b)
        @test C isa ResilientNum{Float32}
        check_contract(C, 10.0)
    end
end

# ── 9. Assinatura de origem ω evolui e permanece determinística ─────────────
@testset "evolução de ω (XOR / soma / trança / modular)" begin
    a = mk(2.0, 0xff00ff00ff00ff00, ld = 1.0, la = 10.0)
    b = mk(3.0, 0x00ff00ff00ff00ff, ld = 1.0, la = 10.0)
    @test (a + b).origin_track == 0xff00ff00ff00ff00 ⊻ 0x00ff00ff00ff00ff
    @test (a - b).origin_track == 0xff00ff00ff00ff00 ⊻ ~UInt64(0x00ff00ff00ff00ff)
    @test (a * b).origin_track == UInt64(0xff00ff00ff00ff00 + 0x00ff00ff00ff00ff)
    # divisão: ω_A · (ω_B|1)⁻¹ mód 2⁶⁴ — determinístico e reversível na origem
    q = a / b
    ω_B = big(0x00ff00ff00ff00ff | 0x01)
    esperado = UInt64(mod(big(0xff00ff00ff00ff00) * invmod(ω_B, big(2)^64), big(2)^64))
    @test q.origin_track == esperado
end
