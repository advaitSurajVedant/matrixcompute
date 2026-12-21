`timescale 1ns/1ps
`default_nettype none

// Queue both source addresses for each reserved input slot. Present A
// then B for each pair. The DMA may request the next pair before data returns.
module matrix_scheduler #(
    parameter integer A_BITS = 8, B_BITS = 4, INPUT_DEPTH = 8
) (
    input  wire clk, rst, running,
    input  wire push,
    input  wire [63:0] src_a, src_b,
    output wire valid,
    input  wire ready,
    output wire [63:0] addr,
    output wire [2:0] beats
);
    localparam integer PTR = INPUT_DEPTH > 1 ? $clog2(INPUT_DEPTH) : 1;
    logic [63:0] a [0:INPUT_DEPTH-1], b [0:INPUT_DEPTH-1];
    logic [PTR-1:0] wr, rd;
    logic [$clog2(INPUT_DEPTH+1)-1:0] count;
    logic select_b;

    assign valid = running && count != 0;
    assign addr = select_b ? b[rd] : a[rd];
    assign beats = select_b ? B_BITS/2 : A_BITS/2;
    wire take = valid && ready;
    wire pop = take && select_b;

    // Capacity is guaranteed by the input FIFO reservation, which lives
    // longer than the corresponding pair of read requests.
    always_ff @(posedge clk) begin
        if (rst) begin
            wr <= 0;
            rd <= 0;
            count <= 0;
            select_b <= 0;
        end else begin
            if (push) begin
                a[wr] <= src_a;
                b[wr] <= src_b;
                wr <= wr == INPUT_DEPTH-1 ? '0 : wr + 1'b1;
            end
            if (take) select_b <= !select_b;
            if (pop) rd <= rd == INPUT_DEPTH-1 ? '0 : rd + 1'b1;
            case ({push, pop})
                2'b10: count <= count + 1'b1;
                2'b01: count <= count - 1'b1;
                default: count <= count;
            endcase
        end
    end
endmodule

`default_nettype wire
