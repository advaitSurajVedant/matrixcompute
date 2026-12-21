`timescale 1ns/1ps
`default_nettype none

// Capture C once, zero unused edge lanes and select a 512-bit write beat.
// The arithmetic core has already rounded and saturated narrow results.
// The host crops this padded tile layout back to the requested M x N.
module matrix_output #(
    parameter integer ELEM_BITS = 4
) (
    input  wire clk, capture, wide_out,
    input  wire [4:0] valid_rows, valid_cols,
    input  wire [8191:0] c_tile,
    input  wire [3:0] beat,
    output wire [511:0] data
);
    // One 1 KiB snapshot survives every AXI stall. The narrow view selects
    // low bits of those same registers, so it needs no second storage bank.
    wire [8191:0] result;
    wire [256*ELEM_BITS-1:0] narrow;
    for (genvar lane = 0; lane < 256; lane = lane + 1) begin : lanes
        logic [31:0] value;
        wire keep = (lane/16 < valid_rows) && (lane%16 < valid_cols);
        always_ff @(posedge clk) begin
            if (capture)
                value <= keep ? c_tile[lane*32 +: 32] : 32'b0;
        end
        assign result[lane*32 +: 32] = value;
        // The core is responsible for rounding and saturation before packing.
        assign narrow[lane*ELEM_BITS +: ELEM_BITS] = value[ELEM_BITS-1:0];
    end
    assign data = wide_out ? result[beat*512 +: 512] : narrow[beat*512 +: 512];
endmodule

`default_nettype wire
