`timescale 1ns/1ps
`default_nettype none

// Implement your arithmetic here. The scheduler handles all addresses,
// input staging, edge masking, result packing and AXI writeback.
// One input handshake transfers two 16x16 tiles in row-major order.
// first_k starts the reduction. last_k ends it. They may both be high.
// Produce ONE C tile per reduction. Hold it until out_valid && out_ready.
// Latency is unrestricted. Accept inputs independently of out_ready.
module matrix_multiply #(
    parameter integer ELEM_BITS = 4
) (
    input  wire clk, rst,           // synchronous reset also flushes aborted jobs
    output wire present,            // tie high once implemented
    input  wire wide_out,           // 1 = INT32, 0 = requantize to ELEM_BITS

    input  wire in_valid,
    output wire in_ready,
    input  wire [256*ELEM_BITS-1:0] a_tile, b_tile,
    input  wire first_k, last_k,

    output wire out_valid,
    input  wire out_ready,
    output wire [8191:0] c_tile     // 256 lanes of 32 bits, lane 0 in low bits
);
    // Fail START explicitly instead of returning fabricated products.
    assign present   = 1'b0;
    assign in_ready  = 1'b0;
    assign out_valid = 1'b0;
    assign c_tile    = '0;
endmodule

`default_nettype wire
