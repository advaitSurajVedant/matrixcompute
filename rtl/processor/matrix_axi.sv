`timescale 1ns/1ps
`default_nettype none

// Convert scheduler requests to the AXI4 master used for PCIM. Each
// transaction moves one aligned 64-byte beat. AW and W can stall separately.
// Return one response pulse after read data or write acknowledgement.
module matrix_axi (
    input  wire         clk,
    input  wire         rst,

    input  wire         req_valid,
    output wire         req_ready,
    input  wire         req_write,
    input  wire [63:0]  req_addr,
    input  wire [511:0] req_wdata,
    output logic        rsp_valid,
    output logic [511:0] rsp_rdata,
    output logic        rsp_error,

    output wire [63:0]  m_axi_awaddr,
    output wire [15:0]  m_axi_awid,
    output wire [7:0]   m_axi_awlen,
    output wire [2:0]   m_axi_awsize,
    output wire [1:0]   m_axi_awburst,
    output logic        m_axi_awvalid,
    input  wire         m_axi_awready,
    output logic [511:0] m_axi_wdata,
    output wire [63:0]  m_axi_wstrb,
    output wire         m_axi_wlast,
    output logic        m_axi_wvalid,
    input  wire         m_axi_wready,
    input  wire [15:0]  m_axi_bid,
    input  wire [1:0]   m_axi_bresp,
    input  wire         m_axi_bvalid,
    output wire         m_axi_bready,

    output wire [63:0]  m_axi_araddr,
    output wire [15:0]  m_axi_arid,
    output wire [7:0]   m_axi_arlen,
    output wire [2:0]   m_axi_arsize,
    output wire [1:0]   m_axi_arburst,
    output logic        m_axi_arvalid,
    input  wire         m_axi_arready,
    input  wire [15:0]  m_axi_rid,
    input  wire [511:0] m_axi_rdata,
    input  wire [1:0]   m_axi_rresp,
    input  wire         m_axi_rlast,
    input  wire         m_axi_rvalid,
    output wire         m_axi_rready
);
    typedef enum logic [1:0] {IDLE, READ, WRITE} state_t;
    state_t state;
    logic [63:0] addr;

    // Single beat, full width, INCR. One ID suffices without reordering.
    assign m_axi_awaddr  = addr;
    assign m_axi_araddr  = addr;
    assign m_axi_awid    = 16'd0;
    assign m_axi_arid    = 16'd0;
    assign m_axi_awlen   = 8'd0;
    assign m_axi_arlen   = 8'd0;
    assign m_axi_awsize  = 3'd6;
    assign m_axi_arsize  = 3'd6;
    assign m_axi_awburst = 2'b01;
    assign m_axi_arburst = 2'b01;
    assign m_axi_wstrb   = {64{1'b1}};
    assign m_axi_wlast   = 1'b1;

    assign req_ready    = !rst && state == IDLE;
    assign m_axi_rready = state == READ && !m_axi_arvalid;
    assign m_axi_bready = state == WRITE && !m_axi_awvalid && !m_axi_wvalid;

    always_ff @(posedge clk) begin
        if (rst) begin
            state         <= IDLE;
            m_axi_awvalid <= 1'b0;
            m_axi_wvalid  <= 1'b0;
            m_axi_arvalid <= 1'b0;
            rsp_valid     <= 1'b0;
            rsp_error     <= 1'b0;
        end else begin
            rsp_valid <= 1'b0;
            rsp_error <= 1'b0;
            case (state)
                IDLE: if (req_valid) begin
                    addr <= req_addr;
                    if (req_write) begin
                        state         <= WRITE;
                        m_axi_awvalid <= 1'b1;
                        m_axi_wvalid  <= 1'b1;
                        m_axi_wdata   <= req_wdata;
                    end else begin
                        state         <= READ;
                        m_axi_arvalid <= 1'b1;
                    end
                end
                READ: begin
                    if (m_axi_arvalid && m_axi_arready)
                        m_axi_arvalid <= 1'b0;
                    if (m_axi_rvalid && m_axi_rready) begin
                        rsp_rdata <= m_axi_rdata;
                        rsp_error <= (m_axi_rresp != 0) || (m_axi_rid != 0) || !m_axi_rlast;
                        rsp_valid <= 1'b1;
                        state     <= IDLE;
                    end
                end
                WRITE: begin
                    // Address and data can be accepted in either order.
                    if (m_axi_awvalid && m_axi_awready)
                        m_axi_awvalid <= 1'b0;
                    if (m_axi_wvalid && m_axi_wready)
                        m_axi_wvalid <= 1'b0;
                    if (m_axi_bvalid && m_axi_bready) begin
                        rsp_error <= (m_axi_bresp != 0) || (m_axi_bid != 0);
                        rsp_valid <= 1'b1;
                        state     <= IDLE;
                    end
                end
                default: state <= IDLE;
            endcase
        end
    end
endmodule

`default_nettype wire
