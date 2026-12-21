`timescale 1ns/1ps
`default_nettype none

// One job owns both DMA engines. After the final write response, read its
// last 64 bytes to order posted writes before DONE. On any transfer error,
// stop producers but let pending AXI requests and responses drain before
// reporting the fault. Only successful jobs guarantee a completed fence.
module matrix_completion (
    input  wire clk, rst, start,
    input  wire [3:0] descriptor_fault,
    input  wire read_idle, write_idle, read_error, write_error,
    input  wire tile_done, tile_final,
    input  wire [63:0] tile_addr,
    input  wire [4:0] tile_beats,
    input  wire req_ready, data_valid,
    output wire launch, running, fence_valid, read_enable,
    output logic [63:0] fence_addr,
    output logic done,
    output logic [3:0] fault
);
    localparam [3:0] READ_ERROR = 5, WRITE_ERROR = 6;
    typedef enum logic [2:0] {IDLE, RUN, FENCE, WAIT_FENCE, DRAIN} state_t;
    state_t state;
    logic [3:0] cause;

    assign launch = start && descriptor_fault == 0;
    assign running = state == RUN;
    assign fence_valid = state == FENCE;
    assign read_enable = running || fence_valid || state == WAIT_FENCE;

    always_ff @(posedge clk) begin
        if (rst) begin
            state <= IDLE;
            done <= 0;
            fault <= 0;
        end else begin
            done <= 0;
            fault <= 0;
            if (read_enable && (read_error || write_error)) begin
                cause <= read_error ? READ_ERROR : WRITE_ERROR;
                state <= DRAIN;
            end else case (state)
                IDLE: if (start) begin
                    fault <= descriptor_fault;
                    if (launch) state <= RUN;
                end
                RUN: if (tile_done && tile_final) begin
                    fence_addr <= tile_addr + {53'd0, tile_beats, 6'd0} - 64;
                    state <= FENCE;
                end
                FENCE: if (req_ready) state <= WAIT_FENCE;
                WAIT_FENCE: if (data_valid) begin
                    done <= 1;
                    state <= IDLE;
                end
                DRAIN: if (read_idle && write_idle) begin
                    fault <= cause;
                    state <= IDLE;
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
