`timescale 1ns/1ps
`default_nettype none

// F2 requires distinct IDs for concurrent reads. Each live ID identifies an
// input slot and the next 64-byte bank to fill. Replies may interleave across
// IDs, even for two fragments of the same operand crossing a page.
module matrix_read_dma #(
    parameter integer MAX_READ_OUTSTANDING = 16, SLOT_BITS = 3
) (
    input  wire         clk, rst, enable,
    input  wire         req_valid,
    output wire         req_ready,
    input  wire [63:0]  req_addr,
    input  wire [2:0]   req_beats,
    input  wire [SLOT_BITS-1:0] req_slot,
    input  wire [2:0]   req_bank,
    output wire [SLOT_BITS-1:0] data_slot,
    output wire [2:0]   data_bank,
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
    localparam integer ID_BITS = MAX_READ_OUTSTANDING > 1 ? $clog2(MAX_READ_OUTSTANDING) : 1;
    logic [MAX_READ_OUTSTANDING-1:0] live;
    logic [ID_BITS-1:0] next_id;
    logic [SLOT_BITS-1:0] slot [0:MAX_READ_OUTSTANDING-1];
    logic [2:0] bank [0:MAX_READ_OUTSTANDING-1];
    logic [2:0] last_bank [0:MAX_READ_OUTSTANDING-1];

    // The address stage holds its request through backpressure and page splits.
    logic [63:0] address;
    logic [SLOT_BITS-1:0] dest_slot;
    logic [2:0] remaining, dest_bank;
    wire [6:0] page_beats = 7'd64 - {1'b0, address[11:6]};
    wire split = page_beats < {4'b0, remaining};
    wire [2:0] burst_beats = split ? page_beats[2:0] : remaining;
    wire issue = m_axi_arvalid && m_axi_arready;

    assign m_axi_arid = next_id;
    assign m_axi_araddr = address;
    assign m_axi_arlen = {5'd0, burst_beats} - 8'd1;
    assign m_axi_arsize = 3'd6;
    assign m_axi_arburst = 2'b01;
    assign m_axi_arvalid = remaining != 0 && !live[next_id];
    assign req_ready = !rst && enable && (remaining == 0 || (issue && !split));
    assign idle = remaining == 0 && live == 0;

    always_ff @(posedge clk) begin
        if (rst) begin
            remaining <= 0;
        end else if (req_valid && req_ready) begin
            address <= req_addr;
            remaining <= req_beats;
            dest_slot <= req_slot;
            dest_bank <= req_bank;
        end else if (issue) begin
            remaining <= remaining - burst_beats;
            if (split) begin
                address <= {address[63:12] + 1'b1, 12'b0};
                dest_bank <= dest_bank + burst_beats;
            end
        end
    end

    // Drain the advertised length even when a response reports an error.
    wire [ID_BITS-1:0] rid = m_axi_rid[ID_BITS-1:0];
    wire known = m_axi_rid < MAX_READ_OUTSTANDING && live[rid];
    wire expected_last = bank[rid] == last_bank[rid];
    wire receive_beat = m_axi_rvalid && m_axi_rready;
    assign m_axi_rready = |live;
    assign error = receive_beat && (!known || m_axi_rresp != 0 || m_axi_rlast != expected_last);
    assign data_valid = receive_beat && !error;
    assign data_slot = slot[rid];
    assign data_bank = bank[rid];
    assign data = m_axi_rdata;

    always_ff @(posedge clk) begin
        if (rst) begin
            live <= 0;
            next_id <= 0;
        end else begin
            if (issue) begin
                live[next_id] <= 1;
                slot[next_id] <= dest_slot;
                bank[next_id] <= dest_bank;
                last_bank[next_id] <= dest_bank + burst_beats - 1'b1;
                next_id <= next_id == MAX_READ_OUTSTANDING-1 ? '0 : next_id + 1'b1;
            end
            if (receive_beat && known) begin
                if (expected_last) live[rid] <= 0;
                else bank[rid] <= bank[rid] + 1'b1;
            end
        end
    end
endmodule

`default_nettype wire
