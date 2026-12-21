`timescale 1ns/1ps
`default_nettype none

// Simulation stand-in for rtl/matrix_multiply.sv. Echo the first A tile
// with signed extension. The testbench independently checks every pair.
module matrix_multiply #(
    parameter integer ELEM_BITS = 4
) (
    input  wire clk, rst,
    output wire present,
    input  wire wide_out,

    input  wire in_valid,
    output wire in_ready,
    input  wire [256*ELEM_BITS-1:0] a_tile, b_tile,
    input  wire first_k, last_k,

    output logic out_valid,
    input  wire out_ready,
    output logic [8191:0] c_tile
);
    localparam integer WIDTH = 256*ELEM_BITS;
    logic expecting_first, stalled;
    logic [2*WIDTH+1:0] held;
    logic [7:0] delay_cycles;
    logic [2:0] latency;
    assign present = 1;
    assign in_ready = !rst && delay_cycles == 0 && latency == 0 && !out_valid;

    always @(posedge clk) begin
        if (rst) begin
            out_valid <= 0;
            expecting_first <= 1;
            stalled <= 0;
            delay_cycles <= 240;
            latency <= 0;
        end else begin
            if (stalled && (in_valid !== 1 || {first_k,last_k,a_tile,b_tile} !== held))
                $fatal(1, "Input changed while the mock was stalled");
            stalled <= in_valid && !in_ready;
            held <= {first_k,last_k,a_tile,b_tile};

            if (delay_cycles != 0) delay_cycles <= delay_cycles - 1;
            if (in_valid && in_ready) begin
                if (first_k !== expecting_first) $fatal(1, "Unexpected first_k");
                expecting_first <= last_k;
                if (first_k) begin
                    for (integer i = 0; i < 256; i = i+1)
                        c_tile[i*32 +: 32] <= $signed(a_tile[i*ELEM_BITS +: ELEM_BITS]);
                end
                if (last_k) latency <= 5;
                // Vary the delay so both banks see backpressure and bubbles.
                delay_cycles <= first_k ? 220 : 7;
            end
            if (latency != 0) begin
                latency <= latency - 1;
                if (latency == 1) out_valid <= 1;
            end
            if (out_valid && out_ready) out_valid <= 0;
        end
    end
endmodule

`default_nettype wire
