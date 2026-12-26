// rv_clk_gate.v - glitch-free clock enable for the core (BUFGCE on FPGA)
module rv_clk_gate (
    input  wire clk,
    input  wire en,
    output wire gclk
);
`ifdef VERILATOR
    reg en_l;
    always @(negedge clk) en_l <= en;
    assign gclk = clk & en_l;
`else
    BUFGCE u_bufg (.I(clk), .CE(en), .O(gclk));
`endif
endmodule
