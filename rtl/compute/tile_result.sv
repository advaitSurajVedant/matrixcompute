`timescale 1ns/1ps
`default_nettype none

// Own the output handshake after the final product retires. Narrow mode
// reuses 16 shifters over 16 clocks. Wide mode exposes the completed sums
// immediately. Both paths keep the tile stable until the dispatcher accepts it.
module tile_result #(parameter integer A_BITS = 8) (
    input  wire clk, rst, complete, wide_out,
    input  wire [4:0] shift,
    input  wire [8191:0] sums,
    output logic out_valid,
    input  wire out_ready,
    output wire [8191:0] c_tile
);
    logic packing;
    logic [3:0] row_index;
    logic [256*A_BITS-1:0] narrow;
    wire [16*A_BITS-1:0] next_row;
    wire [511:0] row_values = packing ? sums[row_index*512 +: 512] : '0;
    wire [8191:0] expanded;
    // Isolate the output bus while the running sums change every cycle.
    assign c_tile = out_valid ? (wide_out ? sums : expanded) : '0;

    for (genvar j = 0; j < 16; j = j+1) begin : round_column
        requantize #(.BITS(A_BITS)) convert (
            .value(row_values[j*32 +: 32]), .shift(shift),
            .result(next_row[j*A_BITS +: A_BITS])
        );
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
            row_index <= 0;
            packing <= !wide_out;
            out_valid <= wide_out;
        end else if (packing) begin
            narrow[row_index*16*A_BITS +: 16*A_BITS] <= next_row;
            row_index <= row_index + 1'b1;
            if (row_index == 15) begin
                packing <= 0;
                out_valid <= 1;
            end
        end else if (out_ready) begin
            out_valid <= 0;
        end
    end
endmodule

`default_nettype wire
