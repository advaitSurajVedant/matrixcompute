`timescale 1ns/1ps
`default_nettype none

// Replay host-packed jobs against the public processor ports. The Python
// golden model checks the resulting memory, independent of DMA or issue order.
module tb_matrix_replay #(
    parameter integer A_BITS = 8, B_BITS = 4, CORE = 0, ROWS = 16,
    parameter integer A_PANEL = 0, INPUT_DEPTH = 8, OUTPUT_DEPTH = 1,
    parameter integer MAX_READ_OUTSTANDING = 16, MAX_WRITE_OUTSTANDING = 24
);
    logic clk = 0, rst = 1;
    always #5 clk = !clk;

    logic [31:0] s_axil_awaddr, s_axil_wdata, s_axil_araddr;
    logic s_axil_awvalid = 0, s_axil_wvalid = 0, s_axil_arvalid = 0;
    wire [3:0] s_axil_wstrb = 4'hf;
    wire s_axil_rready = 1, s_axil_bready = 1;
    wire s_axil_awready, s_axil_wready, s_axil_bvalid, s_axil_arready, s_axil_rvalid;
    wire [1:0] s_axil_bresp, s_axil_rresp;
    wire [31:0] s_axil_rdata;

    wire [63:0] m_axi_awaddr, m_axi_araddr, m_axi_wstrb;
    wire [15:0] m_axi_awid, m_axi_arid;
    wire [7:0] m_axi_awlen, m_axi_arlen;
    wire [2:0] m_axi_awsize, m_axi_arsize;
    wire [1:0] m_axi_awburst, m_axi_arburst;
    wire [511:0] m_axi_wdata;
    wire m_axi_awvalid, m_axi_wvalid, m_axi_wlast, m_axi_arvalid, m_axi_rready, m_axi_bready;
    logic m_axi_rvalid = 0, m_axi_rlast;
    logic [511:0] m_axi_rdata;
    wire [15:0] m_axi_bid = 0;
    logic [15:0] m_axi_rid;
    wire [1:0] m_axi_bresp = 0, m_axi_rresp = 0;

    // Start every region one beat before a page boundary to exercise burst splits.
    localparam integer REGION = 256;
    localparam [63:0] A = 64'h1_0000_0fc0, B = A + REGION*64, C = B + REGION*64;
    logic [511:0] mem [0:3*REGION-1];
    integer a_beats, b_beats, c_beats;
    integer jobs, inputs, outputs;
    integer job = 0, elapsed = 0, written = 0;
    logic fenced = 0;

    // Delay every third request and rotate among ready IDs on each beat.
    localparam integer IDS = MAX_READ_OUTSTANDING;
    logic [IDS-1:0] live = '0;
    integer rd_word [0:IDS-1], rd_left [0:IDS-1], rd_due [0:IDS-1], rd_order [0:IDS-1];
    integer ar = 0, cursor = 0, interrupted = -1;
    integer reorders = 0, interleaves = 0;

    // Write responses remain in order on ID zero.
    localparam integer DEPTH = 32;
    integer aw = 0, w = 0, b = 0;
    integer wr_word [0:DEPTH-1], wr_left [0:DEPTH-1], ack_due [0:DEPTH-1];

    // Sample different bits for AR, AW, W and R. Hold valid responses until accepted.
    logic [31:0] prng;
    logic random_stalls;
    initial begin
        random_stalls = $value$plusargs("stall_seed=%d", prng);
        if (!random_stalls) prng = 1;
    end
    always @(negedge clk)
        prng <= {prng[30:0], prng[31] ^ prng[21] ^ prng[1] ^ prng[0]};

    wire m_axi_arready = !rst && (random_stalls ? prng[0] : elapsed%5 != 1);
    wire m_axi_awready = !rst && aw-b < DEPTH && (random_stalls ? prng[8] : elapsed%7 != 2);
    wire m_axi_wready = w != aw && (random_stalls ? prng[16] : elapsed%4 != 0);
    wire m_axi_bvalid = b != w && elapsed >= ack_due[b%DEPTH];

    matrix_processor #(
        .A_BITS(A_BITS), .B_BITS(B_BITS), .CORE(CORE), .ROWS(ROWS),
        .A_PANEL(A_PANEL), .INPUT_DEPTH(INPUT_DEPTH), .OUTPUT_DEPTH(OUTPUT_DEPTH),
        .MAX_READ_OUTSTANDING(MAX_READ_OUTSTANDING),
        .MAX_WRITE_OUTSTANDING(MAX_WRITE_OUTSTANDING)
    ) dut (.*);

    task automatic check_burst(input logic is_write, input [63:0] addr, input [15:0] id,
                               input [7:0] len, input [2:0] size, input [1:0] burst);
        logic [63:0] last_addr;
        begin
            last_addr = addr + 64*len;
            if (^{addr,id,len,size,burst} === 1'bx ||
                (is_write ? id != 0 : id >= IDS) || len > 3 || size != 6 || burst != 1 || addr[5:0] != 0 ||
                addr[63:12] != last_addr[63:12] || fenced)
                $fatal(1, "Invalid burst on job %0d at %h len=%0d", job, addr, len);
            if (is_write) begin
                if (addr < C || last_addr >= C + 64*c_beats)
                    $fatal(1, "Write outside C on job %0d at %h", job, addr);
            end else if (addr >= C) begin
                if (len != 0 || addr != C + 64*c_beats - 64 || written != c_beats || b != aw)
                    $fatal(1, "Invalid or premature fence on job %0d", job);
                fenced = 1;
            end else if (!((addr >= A && last_addr < A + 64*a_beats) ||
                           (addr >= B && last_addr < B + 64*b_beats)))
                $fatal(1, "Read outside inputs on job %0d at %h", job, addr);
        end
    endtask

    always @(posedge clk) begin
        elapsed <= elapsed + 1;
        if (elapsed > 4_000_000) $fatal(1, "Timeout on job %0d", job);

        if (m_axi_arvalid && m_axi_arready) begin
            check_burst(0, m_axi_araddr, m_axi_arid, m_axi_arlen, m_axi_arsize, m_axi_arburst);
            if (live[m_axi_arid]) $fatal(1, "Read ID %0d reused before RLAST", m_axi_arid);
            live[m_axi_arid] <= 1;
            rd_word[m_axi_arid] <= (m_axi_araddr-A) >> 6;
            rd_left[m_axi_arid] <= m_axi_arlen + 1;
            rd_due[m_axi_arid] <= elapsed + (ar%3 == 0 ? 23 : 5);
            rd_order[m_axi_arid] <= ar;
            ar <= ar + 1;
        end

        if (m_axi_rvalid && m_axi_rready) begin
            if (interrupted >= 0 && interrupted != m_axi_rid)
                interleaves <= interleaves + 1;
            interrupted <= m_axi_rlast ? -1 : integer'(m_axi_rid);
            if (m_axi_rlast) begin
                live[m_axi_rid] <= 0;
                for (integer i=0; i<IDS; i=i+1)
                    if (live[i] && rd_order[i] < rd_order[m_axi_rid])
                        reorders <= reorders + 1;
            end
        end

        // The offered last beat has rd_left == 0 but retains its ID until accepted.
        if (!m_axi_rvalid || m_axi_rready) begin : select_beat
            integer id, chosen;
            chosen = -1;
            for (integer i=0; i<IDS; i=i+1) begin
                id = (cursor + i) % IDS;
                if (chosen < 0 && live[id] && rd_left[id] != 0 && elapsed >= rd_due[id])
                    chosen = id;
            end
            m_axi_rvalid <= 0;
            if (chosen >= 0 && (random_stalls ? prng[24] : elapsed%6 != 3)) begin
                m_axi_rvalid <= 1;
                m_axi_rid <= chosen;
                m_axi_rdata <= mem[rd_word[chosen]];
                m_axi_rlast <= rd_left[chosen] == 1;
                rd_word[chosen] <= rd_word[chosen] + 1;
                rd_left[chosen] <= rd_left[chosen] - 1;
                cursor <= (chosen + 1) % IDS;
            end
        end

        if (m_axi_awvalid && m_axi_awready) begin
            check_burst(1, m_axi_awaddr, m_axi_awid, m_axi_awlen, m_axi_awsize, m_axi_awburst);
            wr_word[aw%DEPTH] <= (m_axi_awaddr-A) >> 6;
            wr_left[aw%DEPTH] <= m_axi_awlen + 1;
            aw <= aw + 1;
        end
        if (m_axi_wvalid && m_axi_wready) begin
            if (m_axi_wlast !== (wr_left[w%DEPTH] == 1) || m_axi_wstrb !== {64{1'b1}} ||
                ^m_axi_wdata === 1'bx || ^mem[wr_word[w%DEPTH]] !== 1'bx)
                $fatal(1, "Malformed or duplicate C beat on job %0d", job);
            mem[wr_word[w%DEPTH]] <= m_axi_wdata;
            written <= written + 1;
            wr_word[w%DEPTH] <= wr_word[w%DEPTH] + 1;
            wr_left[w%DEPTH] <= wr_left[w%DEPTH] - 1;
            if (m_axi_wlast) begin
                ack_due[w%DEPTH] <= elapsed + 19 + w%7;
                w <= w + 1;
            end
        end
        if (m_axi_bvalid && m_axi_bready) b <= b + 1;
    end

    // Drive on falling edges and sample accepted transfers on rising edges.
    task automatic write_reg(input [31:0] addr, value);
        logic aw, w;
        begin
            s_axil_awaddr = addr;
            s_axil_wdata = value;
            s_axil_awvalid = 1;
            s_axil_wvalid = 1;
            while (s_axil_awvalid || s_axil_wvalid) begin
                @(posedge clk);
                aw = s_axil_awready;
                w = s_axil_wready;
                @(negedge clk);
                if (aw) s_axil_awvalid = 0;
                if (w) s_axil_wvalid = 0;
            end
            do @(posedge clk); while (!s_axil_bvalid);
            if (s_axil_bresp !== 0) $fatal(1, "Register write failed at %h", addr);
            @(negedge clk);
        end
    endtask

    task automatic read_reg(input [31:0] addr, output [31:0] value);
        begin
            s_axil_araddr = addr;
            s_axil_arvalid = 1;
            do @(posedge clk); while (!s_axil_arready);
            @(negedge clk);
            s_axil_arvalid = 0;
            do @(posedge clk); while (!s_axil_rvalid);
            if (s_axil_rresp !== 0) $fatal(1, "Register read failed at %h", addr);
            value = s_axil_rdata;
            @(negedge clk);
        end
    endtask

    task automatic load_region(input integer base, count);
        logic [511:0] data;
        for (integer i=0; i<count; i=i+1) begin
            if ($fscanf(inputs, "%h", data) != 1) $fatal(1, "Short input on job %0d", job);
            if (^data === 1'bx)
                $fatal(1, "Unknown input on job %0d", job);
            mem[base+i] = data;
        end
    endtask

    task automatic replay(input integer m, n, k, flags);
        logic [31:0] status;
        integer mt, nt, kt;
        begin
            elapsed = 0;
            written = 0;
            fenced = 0;
            job = job + 1;
            if (job%10 == 0) $display("Replaying job %0d, %0dx%0d x %0dx%0d",job,m,k,k,n);
            mt = (m+15)/16;
            nt = (n+15)/16;
            kt = (k+15)/16;
            a_beats = mt*kt*(A_BITS/2);
            b_beats = kt*nt*(B_BITS/2);
            c_beats = mt*nt*(flags[0] ? 16 : A_BITS/2);
            if (m<1 || n<1 || k<1 || m>2048 || n>2048 || k>2048 || flags<0 || flags>63 ||
                a_beats>REGION || b_beats>REGION || c_beats>REGION)
                $fatal(1, "Invalid job %0d or buffer larger than 16 KiB", job);
            load_region(0, a_beats);
            load_region(REGION, b_beats);
            for (integer i=0; i<c_beats; i=i+1) mem[2*REGION+i] = 'x;

            write_reg('h08, A[31:0]); write_reg('h0c, A[63:32]);
            write_reg('h10, B[31:0]); write_reg('h14, B[63:32]);
            write_reg('h18, C[31:0]); write_reg('h1c, C[63:32]);
            write_reg('h20, m); write_reg('h24, n); write_reg('h28, k);
            write_reg('h2c, flags);
            write_reg(0, 1);
            do read_reg(4, status); while (status === 32'h09);
            if (status !== 32'h0a) $fatal(1, "Job %0d returned STATUS=%h", job, status);

            if (!fenced || |live || m_axi_rvalid || b != aw)
                $fatal(1, "Job %0d finished with incomplete DMA", job);
            for (integer i=0; i<c_beats; i=i+1) begin
                if (^mem[2*REGION+i] === 1'bx) $fatal(1, "Missing C beat %0d on job %0d", i, job);
                $fdisplay(outputs, "%0128h", mem[2*REGION+i]);
            end
        end
    endtask

    initial begin : run
        integer m, n, k, flags, fields;
        logic [31:0] fmt;
        logic [511:0] extra;
        jobs = $fopen("jobs.txt", "r");
        inputs = $fopen("inputs.hex", "r");
        outputs = $fopen("outputs.hex", "w");
        if (!jobs || !inputs || !outputs) $fatal(1, "Cannot open replay files");
        repeat (3) @(negedge clk);
        rst = 0;
        read_reg('h30, fmt);
        if (fmt !== {CORE[7:0],B_BITS[7:0],8'd16,A_BITS[7:0]}) $fatal(1, "Bad FORMAT");
        fields = $fscanf(jobs, "%d %d %d %d", m, n, k, flags);
        while (fields == 4) begin
            replay(m, n, k, flags);
            fields = $fscanf(jobs, "%d %d %d %d", m, n, k, flags);
        end
        if (job == 0 || fields > 0 || !$feof(jobs)) $fatal(1, "Empty or malformed jobs.txt");
        fields = $fscanf(inputs, "%h", extra);
        if (fields > 0 || !$feof(inputs)) $fatal(1, "Unused input data");
        $fclose(jobs);
        $fclose(inputs);
        $fclose(outputs);
        if (INPUT_DEPTH == 8 && IDS == 16 && (reorders == 0 || interleaves == 0))
            $fatal(1, "Default configuration did not reorder and interleave reads");
        $display("PASS replay: %0d jobs, %0d reordered reads, %0d interleaves",
                 job, reorders, interleaves);
        $finish;
    end
endmodule

`default_nettype wire
