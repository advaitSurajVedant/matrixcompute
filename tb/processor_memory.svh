wire [90:0] ar_payload = {m_axi_arid, m_axi_araddr, m_axi_arlen, m_axi_arsize};
wire [74:0] aw_payload = {m_axi_awaddr, m_axi_awlen, m_axi_awsize};
logic [90:0] held_ar;
logic [74:0] held_aw;
logic hold_second_w, stall_result;
wire [8202:0] result_payload = {dut.result_final, dut.result_rows, dut.result_cols, dut.c_tile};
logic [8202:0] held_result;
logic [512:0] held_w;
logic stall_ar, stall_aw, stall_w;

// Each burst pays its own response delay. Waiting on one burst does not
// prevent the next address from being accepted.
integer read_due [0:511], write_due [0:511];
integer next_read, next_write, logical_beat;
integer releases, replacements, aw_hold, w_hold;
logic fence_ok, dma_seen;
localparam integer LONG_STALL = 96;
task automatic enqueue_read;
    integer p, beat, i, j, t, size, offset;
    logic [63:0] addr;
    begin
        p = logical_beat / ((A_BYTES+B_BYTES)/64);
        beat = logical_beat % ((A_BYTES+B_BYTES)/64);
        i = p / check_depth / check_cols;
        j = (p / check_depth) % check_cols;
        t = p % check_depth;
        // Skip cached A only in the expected address stream. requested counts
        // physical beats, including every page fragment and the fence.
        if (A_PANEL && check_depth <= 4 && j != 0 && beat == 0) begin
            beat = A_BYTES/64;
            logical_beat = logical_beat + beat;
        end
        size = m_axi_arlen + 1;
        if (p == pair_count) begin
            addr = C + 64*(output_beats-1);
            if (size != 1 || writes != output_beats || addressed != writes ||
                b_count != aw_count || beat != 0)
                $fatal(1, "Premature or repeated fence");
        end else if (beat < A_BYTES/64) begin
            addr = A + A_BYTES*(i*check_depth+t) + beat*64;
            if (beat+size > A_BYTES/64) $fatal(1, "Read spans two operands");
        end else begin
            addr = B + B_BYTES*(t*check_cols+j) + (beat-A_BYTES/64)*64;
            if (beat+size > (A_BYTES+B_BYTES)/64) $fatal(1, "Read spans two operands");
        end
        if (p > pair_count || requested+size > 512 || m_axi_araddr !== addr ||
            m_axi_arlen > 3 || addr[11:0]+size*64 > 4096 ||
            ^m_axi_arid === 1'bx || m_axi_arid >= MAX_READ_OUTSTANDING ||
            {m_axi_arsize,m_axi_arburst} !== {3'd6,2'b01})
            $fatal(1, "Bad AR at %h, expected %h", m_axi_araddr, addr);
        for (offset=0; offset<size; offset=offset+1) begin
            read_id[requested] = m_axi_arid;
            read_due[requested] = cycles + read_delay;
            read_addr[requested] = addr + offset*64;
            read_last[requested] = offset == size-1;
            logical_beat = logical_beat + 1;
            requested = requested + 1;
        end
        ar_count = ar_count+1;
        inflight = inflight + 1;
        if (inflight > peak_reads) peak_reads = inflight;
    end
endtask

task automatic enqueue_write;
    integer offset, size;
    begin
        size = m_axi_awlen+1;
        if (m_axi_awaddr !== C+64*addressed || size > 4 ||
            addressed+size > output_beats || m_axi_awaddr[11:0]+64*size > 4096 ||
            {m_axi_awid,m_axi_awsize,m_axi_awburst} !== {16'd0,3'd6,2'b01})
            $fatal(1, "Bad AW at %h, expected %h", m_axi_awaddr, C+addressed*64);
        for (offset=0; offset<size; offset=offset+1) begin
            expected_last[addressed] = offset == size-1;
            addressed = addressed+1;
        end
        write_due[aw_count] = cycles + write_delay;
        aw_count = aw_count+1;
        if (aw_count-b_count > peak_writes) peak_writes = aw_count-b_count;
    end
endtask

task automatic consume_write;
    begin
        if (writes >= output_beats || m_axi_wstrb !== {64{1'b1}} ||
            m_axi_wdata !== expected_out[writes])
            $fatal(1, "Incorrect C beat %0d", writes);
        if (demo && writes < 2) begin
            demo_c[writes*2]   = m_axi_wdata[31:0];
            demo_c[writes*2+1] = m_axi_wdata[63:32];
        end
        if (dut.multiply.issue) overlap = overlap + 1;
        write_last[writes] = m_axi_wlast;
        writes = writes+1;
        if (m_axi_wlast) begin
            write_due[w_count] = cycles + write_delay;
            w_count = w_count+1;
        end
    end
endtask

// +profile keeps request channels ready. Other runs stagger each
// channel and hold responses, including the first B, to exercise queue limits.
assign m_axi_arready = !rst && (profile || cycles%5 > 1);
assign m_axi_awready = !rst && aw_hold == 0 && (profile || cycles%7 > 3);
// Hold W through the failing R or B handshake and two subsequent clocks.
// The ordinary W stability assertion covers the entire stall.
assign m_axi_wready = !rst && w_hold == 0 && ((cross_fault || hold_second_w) ? (resume_write >= 0 && cycles >= resume_write)
                                           : (profile ? cycles >= next_write : cycles%4 != 1));

wire hold_for_second = fail_write == 0 && (late_fault || output_beats == 16) &&
                       MAX_WRITE_OUTSTANDING > 1 && b_count == 0;

always @(posedge clk) begin : memory
    if (rst || dut.start) begin
        releases = 0;
        replacements = 0;
        fence_ok = 0;
        dma_seen = 0;
        aw_hold <= delay_aw ? LONG_STALL : 0;
        w_hold <= delay_w ? LONG_STALL : 0;
        logical_beat = 0; requested = 0; addressed = 0; reads = 0; writes = 0;
        aw_count = 0; w_count = 0; b_count = 0; checked_w = 0;
        inflight = 0; peak_reads = 0; peak_writes = 0;
        busy_clocks = 0; issue_clocks = 0; first_result = 0;
        starved = 0; output_wait = 0; overlap = 0; handoffs = 0;
        ar_count = 0; between_tiles = 0; last_result = 0;
        peak_input = 0; peak_output = 0;
        next_read = 0; next_write <= 0;
        resume_write <= -1;
        hold_second_w <= 0;
        stall_result = 0;
        m_axi_rid <= 0;
        stall_ar = 0; stall_aw = 0; stall_w = 0;
        m_axi_rvalid <= 0;
        m_axi_bvalid <= 0;
    end else begin
        if (m_axi_arvalid || m_axi_awvalid || m_axi_wvalid) dma_seen = 1;
        // Count actual stalled VALID cycles. The other channel stays independent.
        if (m_axi_awvalid && aw_hold > 0) aw_hold <= aw_hold-1;
        if (m_axi_wvalid && w_hold > 0) w_hold <= w_hold-1;
        if (delay_aw && aw_count == 0 && m_axi_awvalid && m_axi_awready && w_count == 0)
            $fatal(1, "Expected WLAST before first AW");
        if (delay_w && writes == 0 && m_axi_wvalid && m_axi_wready && aw_count == 0)
            $fatal(1, "Expected AW before first W");

        // Check the retiring tile independently of any producer-side counters.
        // Keep checking during backpressure and through the last fault-drain beat.
        if (dut.busy && dut.tile_valid && dut.tile_addr !== C + releases*beats_per_c*64)
            $fatal(1, "C base changed at tile %0d: got %h expected %h",
                   releases, dut.tile_addr, C + releases*beats_per_c*64);
        if (dut.done && !fence_ok)
            $fatal(1, "DONE before successful final readback");

        if (stall_ar && (!m_axi_arvalid || ar_payload !== held_ar)) $fatal(1, "AR changed while stalled");
        if (stall_aw && (!m_axi_awvalid || aw_payload !== held_aw)) $fatal(1, "AW changed while stalled");
        if (stall_w && (!m_axi_wvalid || {m_axi_wlast,m_axi_wdata} !== held_w)) $fatal(1, "W changed while stalled");
        stall_ar = m_axi_arvalid && !m_axi_arready;
        stall_aw = m_axi_awvalid && !m_axi_awready;
        stall_w = m_axi_wvalid && !m_axi_wready;
        held_ar = ar_payload;
        held_aw = aw_payload;
        held_w = {m_axi_wlast,m_axi_wdata};

        if (stall_result && dut.running && (!dut.out_valid || result_payload !== held_result))
            $fatal(1, "Result data or metadata changed while stalled");
        stall_result = dut.out_valid && !dut.out_ready;
        if (stall_result) held_result = result_payload;
        if ((cross_fault || late_fault) && dut.done) $fatal(1, "DONE on a faulted command");
        if (m_axi_rvalid && m_axi_rready) begin
            if (cross_fault && reads == fail_read) begin
                if (!m_axi_wvalid || m_axi_wready || m_axi_rresp !== 2'b10)
                    $fatal(1, "Expected read error during stalled write");
                resume_write <= cycles + 3;
            end
            if (read_addr[reads] == C + 64*(output_beats-1) &&
                {m_axi_rresp,m_axi_rlast} === 3'b001)
                fence_ok = 1;
            if (read_last[reads]) inflight = inflight-1;
            reads = reads+1;
            next_read = cycles + read_gap;
        end
        if (m_axi_bvalid && m_axi_bready) begin
            if (late_fault && b_count == 0) begin
                if (aw_count != 2 || !m_axi_wvalid || m_axi_wready || m_axi_bresp !== 2'b10)
                    $fatal(1, "Expected C0 write error during stalled C1");
                resume_write <= cycles + 3;
            end
            b_count = b_count+1;
        end
        if (m_axi_arvalid && m_axi_arready) enqueue_read();
        if (m_axi_awvalid && m_axi_awready) enqueue_write();
        if (m_axi_wvalid && m_axi_wready) begin
            consume_write();
            if (late_fault && m_axi_wlast) hold_second_w <= 1;
            next_write <= cycles + 1 + write_gap;
        end
        if (dut.tile_done) begin
            releases = releases + 1;
            if (writes != releases*beats_per_c || addressed != writes)
                $fatal(1, "Released C tile %0d at AW beat %0d W beat %0d", releases, addressed, writes);
            if (dut.capture) replacements = replacements + 1;
        end
        // Check WLAST even if write data preceded its address.
        while (checked_w < addressed && checked_w < writes) begin
            if (write_last[checked_w] !== expected_last[checked_w])
                $fatal(1, "WLAST mismatch at beat %0d", checked_w);
            checked_w = checked_w+1;
        end

        if (!m_axi_rvalid || m_axi_rready) begin
            m_axi_rvalid <= 0;
            if (reads < requested && (profile ? cycles >= read_due[reads] && cycles >= next_read : cycles%5 != 2) &&
                (!cross_fault || reads != fail_read || m_axi_wvalid)) begin
                m_axi_rvalid <= 1;
                m_axi_rid <= read_id[reads];
                m_axi_rdata <= read_addr[reads] >= C ? expected_out[output_beats-1] : tag(read_addr[reads]);
                m_axi_rlast <= read_last[reads] ^ (reads == bad_last);
                m_axi_rresp <= reads == fail_read ? 2'b10 : 2'b00;
            end
        end
        if (!m_axi_bvalid || m_axi_bready) begin
            m_axi_bvalid <= 0;
            if (b_count < aw_count && b_count < w_count &&
                (hold_for_second ? aw_count >= 2 : profile ? cycles >= write_due[b_count] : cycles%23 == 0)) begin
                m_axi_bvalid <= 1;
                m_axi_bresp <= b_count == fail_write ? 2'b10 : 2'b00;
            end
        end
    end

    if (!rst && dut.busy) begin
        busy_clocks = busy_clocks+1;
        if (trace_enabled)
            $display("  %0d,%b,%b,%b,%b,%b,%b,%b,%b,%b,%b", busy_clocks,
                     m_axi_arvalid && m_axi_arready, m_axi_rvalid && m_axi_rready,
                     dut.pop, dut.multiply.issue, dut.capture,
                     m_axi_awvalid && m_axi_awready, m_axi_wvalid && m_axi_wready,
                     m_axi_bvalid && m_axi_bready, dut.tile_done, dut.fence_valid && dut.req_ready);
        if (dut.out_valid && !dut.out_ready) output_wait = output_wait+1;
        if (dut.multiply.issue) begin
            if (issue_clocks == 0) first_issue = busy_clocks;
            issue_clocks = issue_clocks+1;
        end
        if (dut.capture && dut.pop) handoffs = handoffs+1;
        if (dut.capture) begin
            if (first_result == 0) first_result = busy_clocks;
            last_result = busy_clocks;
        end
        if (dut.inputs_q.used > peak_input) peak_input = dut.inputs_q.used;
        if (dut.outputs_q.used > peak_output) peak_output = dut.outputs_q.used;
        if (monitor_pairs && dut.in_ready && !dut.pair_valid && accepted > 0 &&
            accepted < pair_count && accepted % check_depth == 0) between_tiles = between_tiles+1;
        // Count only missed K handoffs inside a tile. Exclude initial fill and drain.
        if (monitor_pairs && dut.in_ready && !dut.in_valid &&
            accepted < pair_count && accepted % check_depth != 0) starved = starved+1;
    end
end
