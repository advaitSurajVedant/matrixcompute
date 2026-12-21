`timescale 1ns/1ps
`default_nettype none

// Consume one aligned A tile, B tile or fence address per request. All reads
// use ID zero, so responses fill the reserved input slots in request order.
// Disabling the producer stops new requests while accepted work drains.
module matrix_read_dma #(
    parameter integer MAX_READ_OUTSTANDING = 16
) (
    input  wire         clk, rst, enable,
    input  wire         req_valid,
    output wire         req_ready,
    input  wire [63:0]  req_addr,
    input  wire [2:0]   req_beats,
    output wire         data_valid,
    output wire [511:0] data,
    output wire         idle, error,

    output wire [63:0]  m_axi_araddr,
    output wire [15:0]  m_axi_arid,
    output wire [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output wire         m_axi_arvalid,
    input  wire         m_axi_arready,
    input  wire [15:0]  m_axi_rid,
    input  wire [511:0] m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output wire         m_axi_rready
);
    localparam integer PTR_BITS = MAX_READ_OUTSTANDING > 1 ? $clog2(MAX_READ_OUTSTANDING) : 1;
    localparam integer COUNT_BITS = $clog2(MAX_READ_OUTSTANDING + 1);
    logic [COUNT_BITS-1:0] outstanding;

    // The address slot holds 1..4 beats. Keep the second fragment in the
    // same slot when a request would cross a 4 KiB boundary.
    logic [63:0] address;
    logic [2:0] remaining;
    wire [6:0] page_beats = 7'd64 - {1'b0, address[11:6]};
    wire split = page_beats < {4'b0, remaining};
    wire [2:0] burst_beats = split ? page_beats[2:0] : remaining;
    wire issue = m_axi_arvalid && m_axi_arready;

    assign m_axi_arid = 0;
    assign m_axi_araddr = address;
    assign m_axi_arlen = {5'd0, burst_beats} - 8'd1;
    assign m_axi_arsize = 3'd6;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arvalid = remaining != 0 && outstanding < MAX_READ_OUTSTANDING;
    assign req_ready = !rst && enable && (remaining == 0 || (issue && !split));
    assign idle = remaining == 0 && outstanding == 0;

    always_ff @(posedge clk) begin
        if (rst) begin
            remaining <= 0;
        end else if (req_valid && req_ready) begin
            address <= req_addr;
            remaining <= req_beats;
        end else if (issue) begin
            remaining <= remaining - burst_beats;
            if (split) address <= {address[63:12] + 1'b1, 12'b0};
        end
    end

    // Record the final beat index for each issued burst. Drain according
    // to ARLEN even when the returned RLAST flag is incorrect.
    logic [1:0] last_index [0:MAX_READ_OUTSTANDING-1];
    logic [PTR_BITS-1:0] head, tail;
    logic [1:0] beat;
    wire expected_last = beat == last_index[head];
    wire receive_beat = m_axi_rvalid && m_axi_rready;
    wire retire = receive_beat && expected_last;

    assign m_axi_rready = outstanding != 0;
    assign error = receive_beat && (m_axi_rresp != 0 || m_axi_rid != 0 ||
                                    m_axi_rlast != expected_last);
    assign data_valid = receive_beat && !error;
    assign data = m_axi_rdata;

    always_ff @(posedge clk) begin
        if (rst) begin
            outstanding <= 0;
            head <= 0;
            tail <= 0;
            beat <= 0;
        end else begin
            case ({issue, retire})
                2'b10: outstanding <= outstanding + 1'b1;
                2'b01: outstanding <= outstanding - 1'b1;
                default: outstanding <= outstanding;
            endcase
            if (issue) begin
                last_index[tail] <= m_axi_arlen[1:0];
                tail <= tail == MAX_READ_OUTSTANDING-1 ? '0 : tail + 1'b1;
            end
            if (receive_beat) beat <= expected_last ? 2'd0 : beat + 1'b1;
            if (retire) head <= head == MAX_READ_OUTSTANDING-1 ? '0 : head + 1'b1;
        end
    end
endmodule

`default_nettype wire
