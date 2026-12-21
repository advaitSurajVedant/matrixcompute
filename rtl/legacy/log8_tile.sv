`timescale 1ns/1ps
`default_nettype none

// Compute ONE P x P output tile of C = A B. During input beat k,
// a_col[i] = encoded A[row_base+i,k] and b_row[j] = encoded B[k,col_base+j].
// This first implementation broadcasts row/column data. No systolic skew.
// For a partial tile, pad out-of-bounds lanes with 8'h7f and ignore their C.
//
// Assert start for one idle clock. n is sampled then. Only beats with both
// in_ready and in_valid high advance k. A start while busy is ignored.
// out_valid pulses when c_tile is ready. The caller must capture it.
// 1 <= MAX_N <= 131071 keeps all signed sums inside 32 bits.
module log8_tile #(
    parameter integer P = 4,
    parameter integer MAX_N = 4096
) (
    input  wire clk,
    input  wire rst,
    input  wire start,
    input  wire [$clog2(MAX_N+1)-1:0] n,
    output logic busy,
    output logic error,
    input  wire in_valid,
    output wire in_ready,
    input  wire [P*8-1:0] a_col,
    input  wire [P*8-1:0] b_row,
    output logic out_valid,
    output wire [P*P*32-1:0] c_tile
);
    localparam integer NW = $clog2(MAX_N+1);
    localparam [NW-1:0] LIMIT = NW'(MAX_N);
    logic [NW-1:0] to_issue, to_retire;
    wire [P*P-1:0] lane_valid;
    wire launch = !rst && !busy && start && (n != 0) && (n <= LIMIT);
    assign in_ready = !rst && busy && (to_issue != 0);
    wire fire = in_ready && in_valid;

    // All lanes are issued in lockstep and have identical latency.
    // Separate issue/retire counters allow arbitrary bubbles and drain.
    always_ff @(posedge clk) begin
        if (rst) begin
            busy      <= 1'b0;
            error     <= 1'b0;
            out_valid <= 1'b0;
            to_issue  <= '0;
            to_retire <= '0;
        end else begin
            error     <= 1'b0;
            out_valid <= 1'b0;
            if (!busy && start) begin
                if (launch) begin
                    busy      <= 1'b1;
                    to_issue  <= n;
                    to_retire <= n;
                end else begin
                    error <= 1'b1;
                end
            end else if (busy) begin
                if (fire) to_issue <= to_issue - 1'b1;
                if (lane_valid[0]) begin
                    to_retire <= to_retire - 1'b1;
                    if (to_retire == 1) begin
                        out_valid <= 1'b1;
                        busy      <= 1'b0;
                    end
                end
            end
        end
    end

    for (genvar i = 0; i < P; i = i + 1) begin : rows
        for (genvar j = 0; j < P; j = j + 1) begin : cols
            localparam integer L = i*P + j;
            wire signed [15:0] term;
            logic signed [31:0] acc;
            log8_product lane (
                .clk(clk), .rst(rst), .in_valid(fire),
                .a_log(a_col[i*8 +: 8]), .b_log(b_row[j*8 +: 8]),
                .out_valid(lane_valid[L]), .product(term)
            );
            always_ff @(posedge clk) begin
                if (rst || launch)
                    acc <= 32'sd0;
                else if (lane_valid[L])
                    acc <= acc + $signed({{16{term[15]}}, term});
            end
            assign c_tile[L*32 +: 32] = acc;
        end
    end
endmodule

`default_nettype wire
