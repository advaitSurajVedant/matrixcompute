`timescale 1ns/1ps
`default_nettype none

// Own the output handshake after the final product retires. Narrow mode
// reuses CONVERTERS shifters over 256/CONVERTERS clocks. Wide mode exposes the completed sums
// immediately. Both paths keep the tile stable until the dispatcher accepts it.
module tile_result #(parameter integer A_BITS = 8, CONVERTERS = 16) (
    input  wire clk, rst, complete, wide_out,
    input  wire [4:0] shift,
    input  wire [8191:0] sums,
    output logic out_valid,
    input  wire out_ready,
    output wire [8191:0] c_tile
);
    localparam integer GROUPS = 256 / CONVERTERS;
    localparam integer WIDTH = CONVERTERS * 32;
    if (CONVERTERS < 16 || CONVERTERS > 256 || 256 % CONVERTERS != 0)
        initial $fatal(1, "CONVERTERS must divide 256 and lie in 16..256");
    logic packing;
    logic [3:0] group_index;
    wire [256*A_BITS-1:0] narrow;
    wire [CONVERTERS*A_BITS-1:0] converted;
    wire [WIDTH-1:0] group_values = packing ? sums[group_index*WIDTH +: WIDTH] : '0;
    wire [8191:0] expanded;
    // Isolate the output bus while the running sums change every cycle.
    assign c_tile = out_valid ? (wide_out ? sums : expanded) : '0;

    for (genvar j = 0; j < CONVERTERS; j = j+1) begin : round_column
        requantize #(.BITS(A_BITS)) convert (
            .value(group_values[j*32 +: 32]), .shift(shift),
            .result(converted[j*A_BITS +: A_BITS])
        );
    end
    // Decode the group once and use local enables instead of a wide variable write.
    for (genvar r = 0; r < GROUPS; r = r+1) begin : packed_rows
        logic [CONVERTERS*A_BITS-1:0] saved;
        always_ff @(posedge clk)
            if (packing && group_index == r) saved <= converted;
        assign narrow[r*CONVERTERS*A_BITS +: CONVERTERS*A_BITS] = saved;
    end
    for (genvar i = 0; i < 256; i = i+1) begin : output_lanes
        wire signed [A_BITS-1:0] lane = narrow[i*A_BITS +: A_BITS];
        wire signed [31:0] extended = lane;
        assign expanded[i*32 +: 32] = extended;
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            out_valid <= 0;
            packing <= 0;
        end else if (complete) begin
            group_index <= 0;
            packing <= !wide_out;
            out_valid <= wide_out;
        end else if (packing) begin
            group_index <= group_index + 1'b1;
            if (group_index == GROUPS-1) begin
                packing <= 0;
                out_valid <= 1;
            end
        end else if (out_ready) begin
            out_valid <= 0;
        end
    end
endmodule

`default_nettype wire
