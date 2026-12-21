`timescale 1ns/1ps
`default_nettype none

// Reserve on the first request. Any bank may fill first, but only the oldest
// complete pair can leave. Per-slot beat counts avoid a separate reorder RAM.
module matrix_input_fifo #(
    parameter integer A_BITS = 8, B_BITS = 4, INPUT_DEPTH = 8, A_PANEL = 0,
    localparam integer PTR = INPUT_DEPTH > 1 ? $clog2(INPUT_DEPTH) : 1
) (
    input  wire clk, rst, reuse_a,
    output wire space,
    input  wire push,
    input  wire [63:0] dest,
    input  wire is_first, is_last, final_tile,
    input  wire [4:0] k_count, row_count, col_count,
    output logic [PTR-1:0] reserve_ptr,
    input  wire [PTR-1:0] data_slot,
    input  wire [2:0] data_bank,
    input  wire data_valid,
    input  wire [511:0] data,

    output wire pair_valid,
    input  wire pop,
    output wire [256*A_BITS-1:0] a_tile,
    output wire [256*B_BITS-1:0] b_tile,
    output wire first_k, last_k, pair_final,
    output wire [4:0] valid_k, pair_rows, pair_cols,
    output wire [63:0] pair_dest
);
    localparam integer BEATS = (A_BITS+B_BITS)/2;
    logic [PTR-1:0] head;
    logic [$clog2(INPUT_DEPTH+1)-1:0] used;
    logic [INPUT_DEPTH-1:0] full;
    logic [81:0] metadata [0:INPUT_DEPTH-1];
    logic [2:0] arrived [0:INPUT_DEPTH-1];

    wire [256*A_BITS-1:0] fresh;
    wire hit = A_PANEL && reuse_a;
    if (A_PANEL) begin : cache
        // The first column fills A at pop, in K order. All later consumers
        // pop before the next row can overwrite it, even with reordered R.
        logic [256*A_BITS-1:0] panel [0:3];
        logic [INPUT_DEPTH-1:0] cached;
        logic [1:0] index;
        assign a_tile = cached[head] ? panel[index] : fresh;
        always_ff @(posedge clk) begin
            if (push) cached[reserve_ptr] <= hit;
            if (rst) index <= 0;
            else if (pop) begin
                if (!cached[head]) panel[index] <= fresh;
                index <= last_k ? 0 : index + 1'b1;
            end
        end
    end else begin : bypass
        assign a_tile = fresh;
    end

    assign space = used < INPUT_DEPTH;
    assign pair_valid = full[head];
    assign {pair_dest, first_k, last_k, pair_final, valid_k, pair_rows, pair_cols} = metadata[head];

    for (genvar s = 0; s < BEATS; s = s+1) begin : banks
        logic [511:0] words [0:INPUT_DEPTH-1];
        always_ff @(posedge clk)
            if (data_valid && data_bank == s) words[data_slot] <= data;
        if (s < A_BITS/2) begin : operand_a
            assign fresh[512*s +: 512] = words[head];
        end else begin : operand_b
            assign b_tile[512*(s-A_BITS/2) +: 512] = words[head];
        end
    end

    function automatic [PTR-1:0] next_slot(input [PTR-1:0] ptr);
        next_slot = ptr == INPUT_DEPTH-1 ? '0 : ptr + 1'b1;
    endfunction

    always_ff @(posedge clk) begin
        if (rst) begin
            reserve_ptr <= 0;
            head <= 0;
            used <= 0;
            full <= 0;
        end else begin
            if (push) begin
                arrived[reserve_ptr] <= hit ? A_BITS/2 : 0;
                metadata[reserve_ptr] <= {dest, is_first, is_last, final_tile,
                                          k_count, row_count, col_count};
                reserve_ptr <= next_slot(reserve_ptr);
            end
            if (data_valid) begin
                arrived[data_slot] <= arrived[data_slot] + 1'b1;
                if (arrived[data_slot] == BEATS-1) full[data_slot] <= 1;
            end
            if (pop) begin
                full[head] <= 0;
                head <= next_slot(head);
            end
            case ({push, pop})
                2'b10: used <= used + 1'b1;
                2'b01: used <= used - 1'b1;
                default: used <= used;
            endcase
        end
    end
endmodule

`default_nettype wire
