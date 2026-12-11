// ═══════════════════════════════════════════════════════════════════════════
//  resilient_r_star_tb — testbench do bloco RPU
//  Gera clock, reset e injeção de erro dinâmico até forçar o tipping point
//  (R* ≤ 1) e observar a recuperação homeostática por hardware.
//
//  Executar (quando houver simulador):
//    iverilog -o rstar.out hw/resilient_r_star_block.v hw/resilient_r_star_tb.v
//    vvp rstar.out
// ═══════════════════════════════════════════════════════════════════════════
`timescale 1ns / 1ps

module resilient_r_star_tb;

    // ── Sinais de estímulo ──────────────────────────────────────────────────
    reg         clk;
    reg         rst_n;
    reg  [9:0]  lambda_adapt;
    reg  [9:0]  lambda_damage;
    reg  [9:0]  alu_error_in;
    reg  [9:0]  landauer_entropy;
    reg  [11:0] origin_track;      // ω — alimenta a mitigação ψ(ω)

    // ── Sinais de monitoramento ─────────────────────────────────────────────
    wire [9:0]  next_damage;
    wire        tipping_point_trigger;

    // ── Unidade sob teste (UUT) ─────────────────────────────────────────────
    resilient_r_star_block uut (
        .clk(clk),
        .rst_n(rst_n),
        .lambda_adapt(lambda_adapt),
        .lambda_damage(lambda_damage),
        .alu_error_in(alu_error_in),
        .landauer_entropy(landauer_entropy),
        .origin_track(origin_track),
        .next_damage(next_damage),
        .tipping_point_trigger(tipping_point_trigger)
    );

    // ── Clock: período 10 ns (100 MHz) — posedges em 5, 15, 25, 35, … ─────
    always begin
        #5 clk = ~clk;
    end

    // ── Estímulos sequenciais (mudam em negedges: sem corrida com o UUT) ───
    initial begin
        clk  = 0;
        rst_n = 0;
        lambda_adapt     = 10'h100;   // 256: margem fixa
        lambda_damage    = 10'h010;   // 16:  dano inicial baixo
        alu_error_in     = 10'h000;
        landauer_entropy = 10'h002;   // dissipação normalizada por ciclo
        origin_track     = 12'hABC;   // ω[1:0] = 00 → shift 2 (ψ = 1/4)

        #20;
        rst_n = 1;
        $display("[SIM] Circuito inicializado. Estado estavel (R* > 1).");

        // ── CENÁRIO 1: operações de baixo erro ──────────────────────────────
        #10;
        alu_error_in  = 10'h005;      // pequeno erro de arredondamento
        lambda_damage = next_damage;  // realimenta o registrador

        #10;
        alu_error_in  = 10'h008;
        lambda_damage = next_damage;

        // ── CENÁRIO 2: estresse entrópico (aproximação do tipping point) ───
        #10;
        $display("[SIM] Injetando estresse entropico na ALU...");
        alu_error_in  = 10'h0A0;      // erro abrupto (160 unidades)
        lambda_damage = next_damage;

        // ── CENÁRIO 3: ativação do gatilho crítico (R* ≤ 1) ────────────────
        #10;
        alu_error_in  = 10'h050;      // 80: dano acumulado + erro > 256
        lambda_damage = next_damage;

        // ── CENÁRIO 4: recuperação homeostática por hardware ────────────────
        #10;
        $display("[SIM] Verificando atenuacao pos-colapso.");
        alu_error_in  = 10'h001;      // volta ao ruído mínimo
        lambda_damage = next_damage;  // opera sobre o valor mitigado (>> 2)

        #30;
        $display("[SIM] Concluida com sucesso.");
        $finish;
    end

    // ── Monitoramento ciclo a ciclo ─────────────────────────────────────────
    initial begin
        $monitor("Tempo: %0tns | λ_adapt: %d | λ_damage: %d | Erro_ALU: %d | Próx_Dano: %d | TRIGGER_R*: %b",
                 $time, lambda_adapt, lambda_damage, alu_error_in,
                 next_damage, tipping_point_trigger);
    end

endmodule
