# Linguagem Segura — Aritmética Resiliente por Design

Implementação testável do modelo descrito em [`Linguagem segura.md`](Linguagem%20segura.md):
cada número carrega, além do payload, um resíduo de origem `ω`, um acumulador de
degradação `λ_damage` e uma margem de adaptação `λ_adapt`, monitorando o índice

```
R* = λ_adapt / λ_damage     estável  ⟺  R* > 1
```

Quando `R* ≤ 1` (tipping point), uma rotina de mitigação homeostática contrai
`λ_damage` até restaurar o equilíbrio — em vez de produzir NaN, estouro ou
corrupção silenciosa.

## Estrutura

```
Linguagem Segura/
├── Linguagem segura.md     ← documento do modelo (formalismo, RTL, testbench)
├── Project.toml            ← pacote Julia ResilientArithmetic
├── src/ResilientArithmetic.jl   ← tipo ResilientNum + operadores + mitigação
├── test/runtests.jl        ← suíte de testes (13.153 asserções)
├── examples/stress.jl      ← os 3 testes de estresse do documento
├── hw/resilient_r_star_block.v  ← RTL do bloco RPU (10 bits, saturação, ψ(ω))
├── hw/resilient_r_star_tb.v     ← testbench (injeção de erro → trigger → recuperação)
└── README.md
```

## Toolchain

| Ferramenta | Status |
|---|---|
| Julia 1.10.2 (`D:\Biblioteca\Desktop-Pessoal\Julia\julia-1.10.2`) | ✅ instalada |
| Icarus Verilog 13.0 (`%LOCALAPPDATA%\Temp\opencode\msys64\ucrt64\bin`) | ✅ instalado (MSYS2 portátil) |
| Chocolatey 2.7.5 | ⚠ presente, mas sem elevação (instalação manual de pacotes falha) |

## Como executar

```powershell
# suíte de testes
julia --project=. -e "using Pkg; Pkg.test()"

# testes de estresse do documento (saída em tela)
julia --project=. examples\stress.jl

# simulação RTL (iverilog 13.0 — MSYS2 portátil)
$iv = "$env:LOCALAPPDATA\Temp\opencode\msys64\ucrt64\bin"
& "$iv\iverilog.exe" -o rstar.out hw\resilient_r_star_block.v hw\resilient_r_star_tb.v
& "$iv\vvp.exe" rstar.out
```

## Tabela de evidências

Cada afirmação do modelo ↔ teste que a comprova (execução real, 100% verde):

| # | Afirmação do documento | Evidência |
|---|---|---|
| 1 | `R* = λ_adapt/λ_damage` é o índice de estabilidade | `test/runtests.jl` → testset *"R* e construção base"* |
| 2 | `Φ(R*)` amplifica o dano conforme `R*→1`, com `Φ→1+e^α` quando `R*→0` | testset *"R* e construção base"* (3 asserções de `funcao_feedback`) |
| 3 | `E_canc` detecta cancelamento catastrófico e dispara o gatilho | testset *"cancelamento catastrófico dispara E_canc e mitiga"* |
| 4 | Divisão sobrevive a singularidade (`v_B≈0`) sem produzir Inf | testset *"divisão por magnitude decrescente e por zero"* |
| 5 | **Lema 1:** `R*` nunca diverge para zero (mitigação restaura) | testset *"propriedade global"* — 2000 operações aleatórias com seed fixa |
| 6 | Mitigação vale para **qualquer** ω (clamp de Lyapunov), inclusive ω≡0 e dano 1e300 | testset *"mitigar_colapso: pior caso ω=0 e dano extremo"* |
| 7 | `λ_adapt` nunca cresce (é `min()` dos operandos) | `check_contract()` chamado em **todos** os testsets |
| 8 | Contrato pós-operatório: sempre `isfinite(payload)`, `λ_damage>0`, `R*>1` | `check_contract()` — 13.153 asserções |
| 9 | ω evolui por XOR (soma), trança (subtração), soma mód 2⁶⁴ (multiplicação) e inverso modular (divisão) | testset *"evolução de ω"* |
| 10 | Funciona em precisão simples (`Float32`) | testset *"operadores em Float32"* |
| 11 | Cadeia de 12 multiplicações não colapsa (3 mitigações observadas) | `examples/stress.jl` → TESTE 3 |
| 12 | Subtração crítica e divisão ×100 mantêm payload finito e `R*>1` | `examples/stress.jl` → TESTES 1 e 2 |
| 13 | RTL Verilog (comparador sem divisor, saturação, `ψ(ω)` por shift) | ✅ **simulado com iverilog 13.0** — ver log da simulação abaixo |

### Log da simulação RTL (iverilog 13.0)

```
dano acumula:    λ_damage 16→18→25→35→197   (erros 5, 8, 160 — R* > 1, sem gatilho)
estresse:        197 + 80 + 2 = 279 > 256   →  ☠ TRIGGER R* ≤ 1  (t=65 ns)
mitigação ψ(ω):  279 >> 2 = 69              →  λ_damage recolhido (ω=0xABC, bits[1:0]=00)
recuperação:     69 + 1 + 2 = 72 < 256      →  trigger limpa, estado estável (t=75 ns)
[SIM] Concluida com sucesso.
```

## Correções sobre o documento original

1. **Layout 64 bits** — mapa de registradores do RTL agora coincide com a Seção 1
   (inclui `ORIGIN_REG[43:32]`, campos de 10 bits, saturação em 1023).
2. **Sistema de unidades** — `κ = 1e20` normaliza joules → unidades adimensionais;
   `α`, `γ` declaradas como parâmetros de projeto, não medições físicas.
3. **Prova** — `λ_a` usa `min()` (como no código); `ψ` é limitado por clamp
   `ψ_max = 1/(2(1+e^α))`, tornando Lyapunov válida para qualquer ω.
4. **`mitigar_colapso` iterativo** — aplicação única não recolhia dano grande
   (`E_canc≈1e7` exigiria ~5 aplicações); agora contrai até `R*>1`.
5. **Bug de divisão por zero** — `ϵ*sign(0)` dava denominador `0` → `Inf`;
   agora usa `±ε` preservando o sinal.
6. **PoC Python** — `precision_loss` era tautologia (sempre `0.1`); agora emula
   arredondamento float32 via `struct`.
