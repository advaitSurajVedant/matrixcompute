`timescale 1ns/1ps
`default_nettype none

// Capture a complete C tile in one clock. Only the head feeds write DMA,
// and only its last successful write response releases that slot. The packed
// output is a view of the same INT32 snapshot, with unused edge lanes zeroed.
module matrix_output_fifo #(
    parameter integer A_BITS = 8, OUTPUT_DEPTH = 2
) (
    input  wire clk, rst, wide_out,
    output wire space,
    input  wire capture, result_final,
    input  wire [63:0] result_addr,
    input  wire [4:0] result_rows, result_cols,
    input  wire [8191:0] c_tile,

    output wire tile_valid, tile_final,
    output wire [63:0] tile_addr,
    output wire [4:0] tile_beats,
    input  wire [3:0] beat,
    output wire [511:0] tile_data,
    input  wire tile_done
);
    localparam integer PTR = OUTPUT_DEPTH > 1 ? $clog2(OUTPUT_DEPTH) : 1;
    logic [PTR-1:0] head, tail;
    logic [$clog2(OUTPUT_DEPTH+1)-1:0] used;
    logic [64:0] metadata [0:OUTPUT_DEPTH-1];

    assign space = used < OUTPUT_DEPTH;
    assign tile_valid = used != 0;
    assign {tile_addr, tile_final} = metadata[head];
    assign tile_beats = wide_out ? 5'd16 : A_BITS/2;

    function automatic [511:0] mask_row(input [511:0] row, input [4:0] cols);
        for (integer j = 0; j < 16; j = j+1)
            mask_row[j*32 +: 32] = j < cols ? row[j*32 +: 32] : 32'd0;
    endfunction

    wire [8191:0] wide;
    wire [256*A_BITS-1:0] narrow;
    for (genvar r = 0; r < 16; r = r+1) begin : rows
        logic [511:0] bank [0:OUTPUT_DEPTH-1];
        always_ff @(posedge clk)
            if (capture)
                bank[tail] <= r < result_rows ? mask_row(c_tile[r*512 +: 512], result_cols) : '0;
        wire [511:0] row = bank[head];
        assign wide[r*512 +: 512] = row;
        for (genvar j = 0; j < 16; j = j+1) begin : pack_column
            assign narrow[(r*16+j)*A_BITS +: A_BITS] = row[j*32 +: A_BITS];
        end
    end
    assign tile_data = wide_out ? wide[beat*512 +: 512] : narrow[beat*512 +: 512];

    always_ff @(posedge clk) begin
        if (rst) begin
            head <= 0;
            tail <= 0;
            used <= 0;
        end else begin
            if (capture) begin
                metadata[tail] <= {result_addr, result_final};
                tail <= tail == OUTPUT_DEPTH-1 ? '0 : tail + 1'b1;
            end
            if (tile_done) head <= head == OUTPUT_DEPTH-1 ? '0 : head + 1'b1;
            case ({capture, tile_done})
                2'b10: used <= used + 1'b1;
                2'b01: used <= used - 1'b1;
                default: used <= used;
            endcase
        end
    end
endmodule

`default_nettype wire
