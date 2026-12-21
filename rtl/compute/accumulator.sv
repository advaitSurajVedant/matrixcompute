`timescale 1ns/1ps
`default_nettype none

// Hold all 256 dot products locally. One physical lane owns a bank of
// 16/ROWS sums, selected by the delayed row-group tag. A first contribution
// overwrites the old sum, so an aborted job needs no bulk register reset.
module accumulator #(parameter integer ROWS = 16) (
    input  wire clk, rst, retire,
    input  wire [5:0] tag,
    input  wire [ROWS*16*32-1:0] terms,
    output logic [8191:0] sums
);
    localparam integer LANES = ROWS*16;
    wire [3:0] group_id = tag[3:0];
    wire clear = tag[5];

    localparam integer GROUP_BITS = LANES*32;
    logic [GROUP_BITS-1:0] bank [0:16/ROWS-1];

    // Commit a complete row group at once. A single vector write avoids
    // propagating 256 transient versions of a wide bus during simulation.
    function automatic [GROUP_BITS-1:0] add_group(
        input [GROUP_BITS-1:0] prior, contribution
    );
        integer i;
        for (i = 0; i < LANES; i = i+1)
            add_group[i*32 +: 32] = prior[i*32 +: 32] + contribution[i*32 +: 32];
    endfunction

    // Clear the feedback before addition so the LUT feeding each carry bit
    // can absorb the clear mux. The first term never depends on the old bank.
    always_ff @(posedge clk) begin
        if (!rst && retire)
            bank[group_id] <= add_group(clear ? '0 : bank[group_id], terms);
    end
    always_comb begin
        for (integer g = 0; g < 16/ROWS; g = g+1)
            sums[g*GROUP_BITS +: GROUP_BITS] = bank[g];
    end
endmodule

`default_nettype wire
