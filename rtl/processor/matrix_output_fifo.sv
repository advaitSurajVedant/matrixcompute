`timescale 1ns/1ps
`default_nettype none

// Snapshot all rows on acceptance. Replace the head on the same clock the
// writer releases it. Packed and wide data share storage and the edge mask.
module matrix_output_fifo #(
    parameter integer A_BITS = 8, OUTPUT_DEPTH = 1
) (
    input  wire clk, rst, wide_out,
    output wire space,
    input  wire capture, result_final,
    input  wire [4:0] result_rows, result_cols,
    input  wire [8191:0] c_tile,

    output wire tile_valid, tile_final,
    output wire [4:0] tile_beats,
    input  wire [3:0] beat,
    output wire [511:0] tile_data,
    input  wire tile_done
);
    localparam integer PTR = OUTPUT_DEPTH > 1 ? $clog2(OUTPUT_DEPTH) : 1;
    logic [PTR-1:0] head, tail;
    logic [$clog2(OUTPUT_DEPTH+1)-1:0] used;
    logic [OUTPUT_DEPTH-1:0] final_flags;

    assign space = used < OUTPUT_DEPTH || tile_done;
    assign tile_valid = used != 0;
    assign tile_final = final_flags[head];
    assign tile_beats = wide_out ? 5'd16 : A_BITS/2;

    wire [31:0] lane [0:255];
    wire [8191:0] wide;
    wire [256*A_BITS-1:0] narrow;
    if (OUTPUT_DEPTH == 1) begin : snapshot
        // The register's synchronous clear pads each lane on capture.
        // Both the data input and the selected WDATA beat stay unmasked.
        for (genvar i = 0; i < 256; i = i+1) begin : lanes
            wire pad = i/16 >= result_rows || i%16 >= result_cols;
            logic [31:0] saved;
            always_ff @(posedge clk)
                if (capture && pad) saved <= 32'd0;
                else if (capture) saved <= c_tile[i*32 +: 32];
            assign lane[i] = saved;
        end
    end else begin : queue
        // Row-wide banks let deeper queues use distributed RAM efficiently.
        for (genvar r = 0; r < 16; r = r+1) begin : rows
            logic [511:0] bank [0:OUTPUT_DEPTH-1];
            wire [511:0] masked;
            for (genvar j = 0; j < 16; j = j+1)
                assign masked[j*32 +: 32] = j < result_cols ? c_tile[(r*16+j)*32 +: 32] : 32'd0;
            always_ff @(posedge clk)
                if (capture) bank[tail] <= r < result_rows ? masked : '0;
            wire [511:0] row = bank[head];
            for (genvar j = 0; j < 16; j = j+1)
                assign lane[r*16+j] = row[j*32 +: 32];
        end
    end
    for (genvar i = 0; i < 256; i = i+1) begin : formats
        assign wide[i*32 +: 32] = lane[i];
        assign narrow[i*A_BITS +: A_BITS] = lane[i][A_BITS-1:0];
    end
    assign tile_data = wide_out ? wide[beat*512 +: 512] : narrow[beat*512 +: 512];

    always_ff @(posedge clk) begin
        if (rst) begin
            head <= 0;
            tail <= 0;
            used <= 0;
        end else begin
            if (capture) begin
                final_flags[tail] <= result_final;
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
