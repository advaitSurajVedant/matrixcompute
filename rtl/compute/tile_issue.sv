`timescale 1ns/1ps
`default_nettype none

// Schedule one 16x16 A/B pair on ROWS physical rows. Each issue broadcasts
// one column of A and one row of B. The exact core revisits the same K
// position for each digit pair. A new pair may replace the old on its last issue.
// The next reduction may load on the same edge that transfers the old C.
module tile_issue #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0, ROWS = 16
) (
    input  wire clk, rst,
    input  wire in_valid, first_k, last_k,
    output wire in_ready,
    input  wire [4:0] valid_k, valid_rows,
    input  wire [256*A_BITS-1:0] a_tile,
    input  wire [256*B_BITS-1:0] b_tile,
    input  wire consumed,

    output wire issue,
    output wire [ROWS*A_BITS-1:0] a_col,
    output wire [16*B_BITS-1:0] b_row,
    output wire [1:0] part,
    output wire [5:0] tag
);
    // Every pair supplies 1..16 valid rows. The output FIFO masks skipped rows.
    wire [3:0] last_row = valid_rows - 5'd1;
    logic [3:0] end_group_id;
    localparam [1:0] LAST_PART = {CORE == 0 && B_BITS == 8, CORE == 0 && A_BITS == 8};

    logic [256*A_BITS-1:0] a;
    logic [256*B_BITS-1:0] b;
    logic active, waiting, first_pair, last_pair;
    logic [3:0] k, end_k, group_id;
    logic [1:0] digit;

    wire last_digit = digit == LAST_PART;
    wire end_group = last_digit && k == end_k;
    wire end_pair = end_group && group_id == end_group_id;
    wire take = in_valid && in_ready;
    assign in_ready = !rst && (!waiting || consumed) &&
                      (!active || (end_pair && !last_pair));
    assign issue = active && !rst;
    assign part = digit;
    // Clear each row group on its first contribution. Finish after the last retires.
    assign tag = {first_pair && k == 0 && digit == 0, last_pair && end_pair, group_id};

    for (genvar i = 0; i < ROWS; i = i+1) begin : select_row
        wire [3:0] row_index = group_id*ROWS + i;
        assign a_col[i*A_BITS +: A_BITS] = a[{row_index,k}*A_BITS +: A_BITS];
    end
    assign b_row = b[k*16*B_BITS +: 16*B_BITS];

    always_ff @(posedge clk) begin
        if (rst) begin
            active <= 0;
            waiting <= 0;
        end else begin
            if (consumed) waiting <= 0;
            if (take) begin
                a <= a_tile;
                b <= b_tile;
                first_pair <= first_k;
                last_pair <= last_k;
                end_group_id <= last_row >> $clog2(ROWS);
                end_k <= valid_k - 1'b1;
                group_id <= 0;
                k <= 0;
                digit <= 0;
                active <= 1;
            end else if (active) begin
                if (end_pair) begin
                    active <= 0;
                    waiting <= last_pair;
                end else if (end_group) begin
                    group_id <= group_id + 1'b1;
                    k <= 0;
                    digit <= 0;
                end else if (last_digit) begin
                    k <= k + 1'b1;
                    digit <= 0;
                end else begin
                    digit <= digit + (A_BITS == 4 ? 2'd2 : 2'd1);
                end
            end
        end
    end
endmodule

`default_nettype wire
