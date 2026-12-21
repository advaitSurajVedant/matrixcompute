`timescale 1ns/1ps
`default_nettype none

// Drain the output FIFO head in ordered, full-width bursts. Reserve one credit
// for the active burst and return it only when its B response arrives.
// Block launches on a bad B. Completion drops enable on the following clock.
// Both halves of an active burst still finish.
module matrix_write_dma #(
    parameter integer MAX_WRITE_OUTSTANDING = 24
) (
    input  wire         clk, rst, enable,
    input  wire         tile_valid, tile_final,
    input  wire         job_launch,
    input  wire [63:0]  c_addr,
    output logic [63:0] tile_addr,
    input  wire [4:0]   tile_beats,
    input  wire [511:0] tile_data,
    output logic [3:0]  beat,
    output wire         tile_done, idle, error,

    output logic [63:0] m_axi_awaddr,
    output wire [15:0]  m_axi_awid,
    output logic [7:0]  m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output logic        m_axi_awvalid,
    input  wire         m_axi_awready,
    output wire [511:0] m_axi_wdata,
    output wire [63:0]  m_axi_wstrb,
    output wire         m_axi_wlast,
    output logic        m_axi_wvalid,
    input  wire         m_axi_wready,
    input  wire [15:0]  m_axi_bid,
    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output wire         m_axi_bready
);
    localparam integer COUNT_BITS = $clog2(MAX_WRITE_OUTSTANDING + 1);
    logic [COUNT_BITS-1:0] posted;
    logic [4:0] issued;

    // Results retire in row-major order. Keep the old base through the last
    // AW and W, even when a replacement arrives on the release edge.
    always_ff @(posedge clk) begin
        if (job_launch) tile_addr <= c_addr;
        else if (tile_done && !tile_final)
            tile_addr <= tile_addr + {53'd0, tile_beats, 6'd0};
    end

    // issued is the exclusive end of the current burst, measured in tile beats.
    wire [63:0] next_addr = tile_addr + {53'd0, issued, 6'd0};
    wire [6:0] page_left = 7'd64 - {1'b0, next_addr[11:6]};
    wire [4:0] remaining = tile_beats - issued;
    wire [2:0] wanted = remaining > 4 ? 3'd4 : remaining[2:0];
    wire [2:0] length = page_left < wanted ? page_left[2:0] : wanted;

    assign m_axi_awid    = 16'd0;
    assign m_axi_awsize  = 3'd6;
    assign m_axi_awburst = 2'b01;
    assign m_axi_wstrb   = {64{1'b1}};
    assign m_axi_wdata   = tile_data;
    assign m_axi_wlast   = m_axi_wvalid && ({1'b0, beat} + 5'd1 == issued);
    assign m_axi_bready  = posted != 0;

    // Either channel may finish first. Reload on the final handshake so
    // consecutive bursts can transfer data on consecutive clocks.
    wire active = m_axi_awvalid || m_axi_wvalid;
    wire send_w = m_axi_wvalid && m_axi_wready;
    wire sent = active && (!m_axi_awvalid || m_axi_awready) &&
                          (!m_axi_wvalid || (send_w && m_axi_wlast));
    wire ack = m_axi_bvalid && m_axi_bready;
    wire [COUNT_BITS-1:0] next_posted = posted + sent - ack;

    assign idle = !active && posted == 0;
    assign error = ack && (m_axi_bresp != 0 || m_axi_bid != 0);
    // After the last address and data transfer, a non-final tile's payload
    // can be replaced. Keep tracking its responses, including errors, across
    // tile boundaries. Only the final tile waits for every B before the fence.
    wire last_response = !active && posted == 1 && ack;
    assign tile_done = enable && tile_valid && !error && issued == tile_beats &&
                       (tile_final ? last_response : sent);
    wire launch = enable && !error && tile_valid && remaining != 0 &&
                  (!active || sent) && next_posted < MAX_WRITE_OUTSTANDING;

    always_ff @(posedge clk) begin
        if (rst) begin
            posted        <= 0;
            issued        <= 0;
            beat          <= 0;
            m_axi_awvalid <= 0;
            m_axi_wvalid  <= 0;
        end else begin
            posted <= next_posted;
            if (m_axi_awvalid && m_axi_awready) m_axi_awvalid <= 0;
            if (send_w) begin
                beat <= beat + 1'b1;
                if (m_axi_wlast) m_axi_wvalid <= 0;
            end
            if (launch) begin
                issued        <= issued + length;
                m_axi_awaddr  <= next_addr;
                m_axi_awlen   <= {5'd0, length} - 8'd1;
                m_axi_awvalid <= 1;
                m_axi_wvalid  <= 1;
            end
            if (tile_done) begin
                issued <= 0;
                beat   <= 0;
            end
        end
    end
endmodule

`default_nettype wire
