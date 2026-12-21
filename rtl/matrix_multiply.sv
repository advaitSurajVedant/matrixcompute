`timescale 1ns/1ps
`default_nettype none

// Replace this body with the arithmetic pipeline. No latency is assumed.
// Accept one 8x8 A/B tile pair on in_valid && in_ready. The pair belongs
// to one output tile. Begin its reduction at first_k, finish at last_k.
// Return exactly one 8x8 C tile per reduction. Hold it until out_ready.
// The lowest bits hold the top-left element. All tiles are row-major.
module matrix_multiply (
    input  wire          clk,
    input  wire          rst,       // synchronous, also flushes aborted jobs
    output wire          present,   // tie high once implemented

    input  wire          in_valid,
    output wire          in_ready,
    input  wire [511:0]  a_tile, b_tile,
    input  wire          first_k, last_k,

    output wire          out_valid,
    input  wire          out_ready,
    output wire [2047:0] c_tile
);
    // Fail START explicitly instead of returning fabricated products.
    assign present   = 1'b0;
    assign in_ready  = 1'b0;
    assign out_valid = 1'b0;
    assign c_tile    = '0;
endmodule

`default_nettype wire
