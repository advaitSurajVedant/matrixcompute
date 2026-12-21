`timescale 1ns/1ps
`default_nettype none

// CPU command slot on AXI4-Lite. START locks the descriptor through DMA
// completion. Sticky status allows polling. FORMAT identifies the build,
// while FLAGS selects wide output or a rounded right shift per job.
module matrix_regs #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0
) (
    input  wire clk,
    input  wire rst,

    input  wire [31:0] s_axil_awaddr,
    input  wire        s_axil_awvalid,
    output wire        s_axil_awready,
    input  wire [31:0] s_axil_wdata,
    input  wire [3:0]  s_axil_wstrb,
    input  wire        s_axil_wvalid,
    output wire        s_axil_wready,
    output logic [1:0] s_axil_bresp,
    output logic       s_axil_bvalid,
    input  wire        s_axil_bready,

    input  wire [31:0] s_axil_araddr,
    input  wire        s_axil_arvalid,
    output wire        s_axil_arready,
    output logic [31:0] s_axil_rdata,
    output logic [1:0]  s_axil_rresp,
    output logic        s_axil_rvalid,
    input  wire         s_axil_rready,

    output logic        start,
    output logic        busy,
    output wire [63:0]  a_addr, b_addr, c_addr,
    output wire [31:0]  m, n, k,
    output logic        wide_out,
    output logic [4:0]  shift,
    input  wire         core_present,
    input  wire         done,
    input  wire [3:0]   fault
);
    localparam [31:0] CONTROL = 32'h00, STATUS = 32'h04;
    localparam [31:0] FLAGS = 32'h2c, FORMAT = 32'h30;
    localparam [1:0] OKAY = 2'b00, SLVERR = 2'b10;
    localparam [3:0] NO_CORE = 4'd1;

    // Index by the word offset, 0x08 through 0x28 inclusive.
    logic [31:0] args [2:10];
    assign a_addr = {args[3], args[2]};
    assign b_addr = {args[5], args[4]};
    assign c_addr = {args[7], args[6]};
    assign m = args[8];
    assign n = args[9];
    assign k = args[10];

    function automatic is_arg(input [31:0] addr);
        is_arg = (addr[1:0] == 0 && addr >= 32'h08 && addr <= 32'h28);
    endfunction

    logic finished;
    logic [3:0] fault_code;
    wire [31:0] status_word = {24'b0, fault_code, core_present,
                               |fault_code, finished, busy};

    // Snapshot the addressed word. A stalled read must retain its original
    // status even if the scheduler completes while RREADY is low.
    assign s_axil_arready = !s_axil_rvalid;
    always_ff @(posedge clk) begin
        if (rst) begin
            s_axil_rvalid <= 1'b0;
            s_axil_rdata  <= '0;
            s_axil_rresp  <= OKAY;
        end else if (s_axil_arvalid && s_axil_arready) begin
            s_axil_rvalid <= 1'b1;
            s_axil_rresp  <= OKAY;
            if (s_axil_araddr == STATUS)
                s_axil_rdata <= status_word;
            else if (s_axil_araddr == FLAGS)
                s_axil_rdata <= {26'b0, shift, wide_out};
            else if (s_axil_araddr == FORMAT)
                s_axil_rdata <= {CORE[7:0], B_BITS[7:0], 8'd16, A_BITS[7:0]};
            else if (is_arg(s_axil_araddr))
                s_axil_rdata <= args[s_axil_araddr[5:2]];
            else begin
                s_axil_rdata <= '0;
                if (s_axil_araddr != CONTROL) s_axil_rresp <= SLVERR;
            end
        end else if (s_axil_rready) begin
            s_axil_rvalid <= 1'b0;
        end
    end

    // AXI permits either half of a write to arrive first. Reject the whole
    // write if either half arrived while the argument registers were locked.
    logic aw_full, w_full, locked;
    logic [31:0] addr, data;
    logic [3:0] strb;
    assign s_axil_awready = !aw_full && !s_axil_bvalid;
    assign s_axil_wready  = !w_full  && !s_axil_bvalid;
    wire take_aw = s_axil_awvalid && s_axil_awready;
    wire take_w  = s_axil_wvalid  && s_axil_wready;

    integer i;
    always_ff @(posedge clk) begin
        if (rst) begin
            aw_full       <= 1'b0;
            w_full        <= 1'b0;
            locked        <= 1'b0;
            s_axil_bvalid <= 1'b0;
            s_axil_bresp  <= OKAY;
            start         <= 1'b0;
            busy          <= 1'b0;
            finished      <= 1'b0;
            fault_code    <= '0;
            wide_out      <= 1'b0;
            shift         <= 0;
            for (i = 2; i <= 10; i = i+1) args[i] <= '0;
        end else begin
            start <= 1'b0;
            if (busy && (done || |fault)) begin
                busy       <= 1'b0;
                finished   <= done && (fault == 0);
                fault_code <= fault;
            end

            if (take_aw) begin
                addr    <= s_axil_awaddr;
                aw_full <= 1'b1;
            end
            if (take_w) begin
                data   <= s_axil_wdata;
                strb   <= s_axil_wstrb;
                w_full <= 1'b1;
            end
            if ((take_aw || take_w) && busy) locked <= 1'b1;
            if (s_axil_bready) s_axil_bvalid <= 1'b0;

            if (aw_full && w_full) begin
                aw_full       <= 1'b0;
                w_full        <= 1'b0;
                locked        <= 1'b0;
                s_axil_bvalid <= 1'b1;
                s_axil_bresp  <= OKAY;
                if (locked || busy) begin
                    s_axil_bresp <= SLVERR;
                end else if (addr == CONTROL) begin
                    // Bit 0 starts a job and clears old status. Bit 1 alone
                    // acknowledges a completion without launching a job.
                    if (strb[0] && data[0]) begin
                        start      <= core_present;
                        busy       <= core_present;
                        finished   <= 1'b0;
                        fault_code <= core_present ? 4'd0 : NO_CORE;
                    end else if (strb[0] && data[1]) begin
                        finished   <= 1'b0;
                        fault_code <= '0;
                    end
                end else if (addr == FLAGS) begin
                    if (strb[0]) {shift, wide_out} <= data[5:0];
                end else if (is_arg(addr)) begin
                    for (i = 0; i < 4; i = i+1)
                        if (strb[i]) args[addr[5:2]][i*8 +: 8] <= data[i*8 +: 8];
                end else begin
                    s_axil_bresp <= SLVERR;
                end
            end
        end
    end
endmodule

`default_nettype wire
