# ═══════════════════════════════════════════════════════════════════════════
#  stress.jl — reproduz os 3 testes de estresse de "Linguagem segura.md"
#  Executar:  julia --project=. examples/stress.jl
# ═══════════════════════════════════════════════════════════════════════════
using ResilientArithmetic

mk(v, ω; ld = 1.0, la = 10.0) = ResilientNum{Float64}(v, UInt64(ω), ld, la)
line(tag, n) = println(rpad(tag, 14), "valor=", rpad(string(round(n.payload; sigdigits = 8)), 16),
                       "R*=", rpad(round(r_star(n); digits = 4), 9),
                       "λ_damage=", round(n.λ_damage; digits = 4))

println("═"^78)
println("TESTE 1: Subtração crítica (cancelamento catastrófico)")
println("═"^78)
a = mk(1.0000001, 0x0000fafb; ld = 1.0, la = 15.0)
b = mk(1.0000000, 0x0000fcfd; ld = 1.0, la = 15.0)
sub = a - b
line("a - b", sub)
println("  → E_canc ≈ ", round(0.5 * abs(a.payload + b.payload) / abs(sub.payload); digits = 1),
        " injetou dano; gatilho disparou e a mitigação restaurou R* > 1: ",
        r_star(sub) > 1 ? "✓" : "✗")

println()
println("═"^78)
println("TESTE 2: Divisão por magnitude decrescente (×100 por ciclo)")
println("═"^78)
small = mk(0.01, 0x0000fefe; ld = 1.2, la = 15.0)
loop = a
for i in 1:4
    global loop = loop / small
    line("divisão $i", loop)
end
println("  → payload finito: ", isfinite(loop.payload) ? "✓" : "✗",
        " | contrato R* > 1: ", r_star(loop) > 1 ? "✓" : "✗")

println()
println("═"^78)
println("TESTE 3: Cadeia de multiplicações (12 iterações)")
println("═"^78)
estado = mk(1.5, 0x1a2b3c4d; ld = 1.0, la = 10.0)
y = mk(1.05, 0x5e6f7a8b; ld = 1.0, la = 10.0)
println(rpad("Estado inicial", 14), "valor=", estado.payload,
        " R*=", r_star(estado), " λ_damage=", estado.λ_damage)
mitigacoes = 0
prev_damage = estado.λ_damage
for i in 1:12
    global estado = estado * y
    # detecta mitigação: o dano cai em vez de crescer
    (estado.λ_damage < prev_damage) && (global mitigacoes += 1)
    global prev_damage = estado.λ_damage
    line("iteração $i", estado)
end
println("  → payload ≈ 1.5·1.05¹² = ", round(1.5 * 1.05^12; digits = 6),
        " | mitigações disparadas: ", mitigacoes,
        " | contrato R* > 1 sempre: ", r_star(estado) > 1 ? "✓" : "✗")

println()
println("═"^78)
println("RESULTADO: ", all(isfinite, [sub.payload, loop.payload, estado.payload]) &&
        r_star(sub) > 1 && r_star(loop) > 1 && r_star(estado) > 1 ?
        "✓ nenhum NaN/Inf, nenhum colapso — R* restaurado em todos os casos" :
        "✗ falha de contrato")
println("═"^78)
