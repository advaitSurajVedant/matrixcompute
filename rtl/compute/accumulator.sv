`timescale 1ns/1ps
`default_nettype none

// Hold all 256 dot products locally. One physical lane owns a bank of
// 16/ROWS sums, selected by the delayed row-group tag. A first contribution
// overwrites the old sum, so an aborted job needs no bulk register reset.
module accumulator #(parameter integer ROWS = 16) (
    input  wire clk, rst, retire,
    input  wire [5:0] tag,
    input  wire [ROWS*16*32-1:0] terms,
    output wire [8191:0] sums
);
    localparam integer LANES = ROWS*16;
    wire [3:0] group_id = tag[3:0];
    wire clear = tag[5];

    for (genvar i = 0; i < LANES; i = i+1) begin : lanes
        logic [31:0] bank [0:16/ROWS-1];
        wire [31:0] prior = clear ? 32'd0 : bank[group_id];
        always_ff @(posedge clk)
            if (!rst && retire)
                bank[group_id] <= prior + terms[i*32 +: 32];

        for (genvar g = 0; g < 16/ROWS; g = g+1) begin : groups
            assign sums[(g*LANES+i)*32 +: 32] = bank[g];
        end
    end
endmodule

`default_nettype wire
