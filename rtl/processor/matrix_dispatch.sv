`timescale 1ns/1ps
`default_nettype none

// The core holds its result and stops accepting pairs under backpressure.
// Save one destination per reduction. No output reservation is needed.
module matrix_dispatch (
    input  wire clk, running,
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
    assign in_valid = running && pair_valid;
    assign pop = in_valid && in_ready;
    assign out_ready = running && output_space;
    assign capture = out_valid && out_ready;

    // On simultaneous capture and pop the output FIFO samples the old tag.
    always_ff @(posedge clk) begin
        if (pop && first_k) begin
            result_addr <= pair_dest;
            result_rows <= pair_rows;
            result_cols <= pair_cols;
            result_final <= pair_final;
        end
    end
endmodule

`default_nettype wire
