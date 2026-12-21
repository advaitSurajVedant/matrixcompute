`timescale 1ns/1ps
`default_nettype none

// Split A[M,K] x B[K,N] into ceil(M/16) x ceil(N/16) output tiles.
// For C[i,j], fetch A[i,p] and B[p,j] for every K block p. Only K's
// final block can be short. Mask the final output edges at writeback.
// The last read drains posted writes before DONE becomes visible.
module matrix_scheduler #(
    parameter integer A_BITS = 8, B_BITS = 4
) (
    input  wire          clk, rst, start, wide_out,
    input  wire [63:0]   a_addr, b_addr, c_addr,
    input  wire [31:0]   m, n, k,
    output logic         done,
    output logic [3:0]   fault,

    output wire          req_valid, req_write,
    input  wire          req_ready,
    output wire [63:0]   req_addr,
    input  wire          rsp_valid, rsp_error,

    // Allocate a FIFO bank before reading A. Commit it on the last B beat.
    input  wire          space, in_valid,
    output wire          core_rst, put_a, put_b, is_first, is_last,
    output wire [4:0]    k_count,

    // The input and output DMA phases share the same 64-byte beat index.
    input  wire          out_valid,
    output wire          out_ready,
    output wire [4:0]    valid_rows, valid_cols,
    output logic [3:0]   beat
);
    localparam [3:0] READ_ERROR = 5, WRITE_ERROR = 6;
    localparam integer A_BYTES = 32 * A_BITS;
    localparam integer B_BYTES = 32 * B_BITS;
    wire [28:0] rows, cols, depth;
    wire [63:0] a_stride, b_stride;
    wire [3:0] descriptor_fault;

    matrix_descriptor #(.A_BITS(A_BITS), .B_BITS(B_BITS)) descriptor (
        .m(m), .n(n), .k(k), .wide_out(wide_out),
        .a_addr(a_addr), .b_addr(b_addr), .c_addr(c_addr),
        .rows(rows), .cols(cols), .depth(depth),
        .a_stride(a_stride), .b_stride(b_stride), .fault(descriptor_fault)
    );

    typedef enum logic [3:0] {
        IDLE, GET_A, WAIT_A, GET_B, WAIT_B, WAIT_C,
        PUT_C, WAIT_WRITE, FENCE, WAIT_FENCE
    } state_t;
    state_t state;
    // C[i,j] consumes (A[i,p], B[p,j]) for p = 0 .. depth-1.
    logic [28:0] i, j, p;
    logic [63:0] a_row, b_col;
    logic [63:0] a_ptr, b_ptr, c_ptr;
    wire last_a_beat = beat == A_BYTES/64 - 1;
    wire last_b_beat = beat == B_BYTES/64 - 1;
    wire last_output_beat = wide_out ? (beat == 15) : last_a_beat;
    wire last_p = p == depth - 1'b1;
    wire last_col = j == cols - 1'b1;
    wire last_row = i == rows - 1'b1;
    wire failed = rsp_valid && rsp_error;

    assign core_rst = rst || start || failed;
    assign put_a = state == WAIT_A && rsp_valid && !rsp_error;
    assign put_b = state == WAIT_B && rsp_valid && !rsp_error;
    assign is_first = p == 0;
    assign is_last = last_p;
    assign k_count = (last_p && |k[3:0]) ? {1'b0,k[3:0]} : 5'd16;

    // No more input will be enqueued in WAIT_C. Wait for the core
    // to accept the last pair before taking its result.
    assign out_ready = state == WAIT_C && !in_valid;
    assign req_valid = (state == GET_A && space) || state == GET_B ||
                       state == PUT_C || state == FENCE;
    assign req_write = state == PUT_C;
    wire [63:0] read_base = state == GET_A ? a_ptr : b_ptr;
    assign req_addr = (state == GET_A || state == GET_B) ?
                      read_base + {54'd0,beat,6'd0} : c_ptr;

    assign valid_rows = (last_row && |m[3:0]) ? {1'b0,m[3:0]} : 5'd16;
    assign valid_cols = (last_col && |n[3:0]) ? {1'b0,n[3:0]} : 5'd16;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            done <= 0;
            fault <= 0;
        end else begin
            done <= 0;
            fault <= 0;
            if (failed) begin
                fault <= state == WAIT_WRITE ? WRITE_ERROR : READ_ERROR;
                state <= IDLE;
            end else case (state)
                IDLE: if (start) begin
                    if (descriptor_fault != 0)
                        fault <= descriptor_fault;
                    else begin
                        beat <= 0;
                        i <= 0;
                        j <= 0;
                        p <= 0;
                        a_row <= a_addr;
                        b_col <= b_addr;
                        a_ptr <= a_addr;
                        b_ptr <= b_addr;
                        c_ptr <= c_addr;
                        state <= GET_A;
                    end
                end
                GET_A: if (req_valid && req_ready) state <= WAIT_A;
                WAIT_A: if (rsp_valid) begin
                    beat <= last_a_beat ? 0 : beat + 1'b1;
                    state <= last_a_beat ? GET_B : GET_A;
                end
                GET_B: if (req_ready) state <= WAIT_B;
                WAIT_B: if (rsp_valid) begin
                    beat <= last_b_beat ? 0 : beat + 1'b1;
                    if (!last_b_beat) state <= GET_B;
                    else if (last_p) state <= WAIT_C;
                    else begin
                        p <= p + 1'b1;
                        a_ptr <= a_ptr + A_BYTES;
                        b_ptr <= b_ptr + b_stride;
                        state <= GET_A;
                    end
                end
                WAIT_C: if (out_valid && out_ready) state <= PUT_C;
                PUT_C: if (req_ready) state <= WAIT_WRITE;
                WAIT_WRITE: if (rsp_valid) begin
                    if (!last_output_beat) begin
                        beat <= beat + 1'b1;
                        c_ptr <= c_ptr + 64;
                        state <= PUT_C;
                    end else if (last_row && last_col) begin
                        state <= FENCE;
                    end else begin
                        // Advance one C tile. Restart the reduction at p=0.
                        c_ptr <= c_ptr + 64;
                        beat <= 0;
                        p <= 0;
                        if (last_col) begin
                            i <= i + 1'b1;
                            j <= 0;
                            a_row <= a_row + a_stride;
                            a_ptr <= a_row + a_stride;
                            b_col <= b_addr;
                            b_ptr <= b_addr;
                        end else begin
                            j <= j + 1'b1;
                            a_ptr <= a_row;
                            b_col <= b_col + B_BYTES;
                            b_ptr <= b_col + B_BYTES;
                        end
                        state <= GET_A;
                    end
                end
                // Request an ordered read of the final output beat after
                // all write responses. C must be readable as well as writable.
                FENCE: if (req_ready) state <= WAIT_FENCE;
                WAIT_FENCE: if (rsp_valid) begin
                    done <= 1;
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
