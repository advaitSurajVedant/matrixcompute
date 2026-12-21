`timescale 1ns/1ps
`default_nettype none

// The multiplier owns one reduction at a time. Claim an output slot with
// its first K pair. Later pairs cannot be blocked by writeback on that tile.
// Keep destination and edge metadata here while the input queue moves on.
module matrix_dispatch (
    input  wire clk, rst, running,
    input  wire pair_valid, first_k, pair_final,
    input  wire [63:0] pair_dest,
    input  wire [4:0] pair_rows, pair_cols,
    output wire pop,
    output wire in_valid,
    input  wire in_ready, out_valid,
    output wire out_ready,

    input  wire output_space,
    output wire capture,
    output logic [63:0] result_addr,
    output logic [4:0] result_rows, result_cols,
    output logic result_final
);
    logic reserved;
    assign in_valid = running && pair_valid && (first_k ? !reserved && output_space : reserved);
    assign pop = in_valid && in_ready;
    assign out_ready = running && reserved;
    assign capture = out_valid && out_ready;

    always_ff @(posedge clk) begin
        if (rst) begin
            reserved <= 0;
        end else if (pop && first_k) begin
            reserved <= 1;
            result_addr <= pair_dest;
            result_rows <= pair_rows;
            result_cols <= pair_cols;
            result_final <= pair_final;
        end else if (capture) begin
            reserved <= 0;
        end
    end
endmodule

`default_nettype wire
