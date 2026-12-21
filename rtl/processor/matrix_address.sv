`timescale 1ns/1ps
`default_nettype none

// Walk C[i,j] in row-major order. Hold A[i,p], B[p,j] and the C tag
// until the scheduler has handed both operand requests to the read DMA.
module matrix_address #(
    parameter integer A_BITS = 8, B_BITS = 4
) (
    input  wire clk, rst, launch, advance, wide_out,
    input  wire [63:0] a_addr, b_addr, c_addr, a_stride, b_stride,
    input  wire [28:0] rows, cols, depth,
    input  wire [3:0] m_tail, n_tail, k_tail,
    output logic valid,
    output logic [63:0] src_a, src_b, dest,
    output wire later_column, first_k, last_k, final_tile,
    output wire [4:0] valid_k, valid_rows, valid_cols
);
    localparam integer A_BYTES = 32 * A_BITS;
    localparam integer B_BYTES = 32 * B_BITS;
    logic [28:0] i, j, p;
    logic [63:0] row_base, col_base;

    wire last_row = i == rows - 1'b1;
    wire last_col = j == cols - 1'b1;
    assign later_column = j != 0;
    assign first_k = p == 0;
    assign last_k = p == depth - 1'b1;
    assign final_tile = last_row && last_col;
    assign valid_rows = (last_row && |m_tail) ? {1'b0, m_tail} : 5'd16;
    assign valid_cols = (last_col && |n_tail) ? {1'b0, n_tail} : 5'd16;
    assign valid_k = (last_k && |k_tail) ? {1'b0, k_tail} : 5'd16;

    always_ff @(posedge clk) begin
        if (rst) begin
            valid <= 0;
        end else if (launch) begin
            valid <= 1;
            i <= 0;
            j <= 0;
            p <= 0;
            row_base <= a_addr;
            col_base <= b_addr;
            src_a <= a_addr;
            src_b <= b_addr;
            dest <= c_addr;
        end else if (advance) begin
            if (!last_k) begin
                p <= p + 1'b1;
                src_a <= src_a + A_BYTES;
                src_b <= src_b + b_stride;
            end else if (final_tile) begin
                valid <= 0;
            end else begin
                p <= 0;
                dest <= dest + (wide_out ? 1024 : A_BYTES);
                if (last_col) begin
                    i <= i + 1'b1;
                    j <= 0;
                    row_base <= row_base + a_stride;
                    col_base <= b_addr;
                    src_a <= row_base + a_stride;
                    src_b <= b_addr;
                end else begin
                    j <= j + 1'b1;
                    col_base <= col_base + B_BYTES;
                    src_a <= row_base;
                    src_b <= col_base + B_BYTES;
                end
            end
        end
    end
endmodule

`default_nettype wire
