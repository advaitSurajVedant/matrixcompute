// Accumulate accepted pairs until last_k, then check every C lane on transfer.
// Use integer products for both exact cores and rounded real logs for direct.
class matrix_scoreboard extends uvm_scoreboard;
    `uvm_component_utils(matrix_scoreboard)
    uvm_analysis_imp #(matrix_item, matrix_scoreboard) observed;
    longint signed sums [LANES];
    bit active, pending, wide;
    int unsigned shift, pairs, checked;

    function new(string name, uvm_component parent);
        super.new(name, parent);
        observed = new("observed", this);
    endfunction

    function automatic int log_code(int x);
        return $rtoi($floor(128.0 * $ln(real'(x)) / $ln(2.0) + 0.5));
    endfunction

    function automatic int product(int a, int b);
        int code, magnitude;
        if (CORE != 1) return a * b;
        if (a == 0 || b == 0) return 0;
        code = log_code(a < 0 ? -a : a) + log_code(b < 0 ? -b : b);
        magnitude = $rtoi($floor($pow(2.0, code / 128.0) + 0.5));
        return ((a < 0) != (b < 0)) ? -magnitude : magnitude;
    endfunction

    function automatic int requantize(longint signed x);
        longint signed magnitude, rounded;
        int limit = 1 << (A_BITS-1);
        if (wide) return int'(x);
        magnitude = x < 0 ? -x : x;
        if (shift != 0) magnitude = (magnitude + (64'sd1 << (shift-1))) >> shift;
        rounded = x < 0 ? -magnitude : magnitude;
        if (rounded >= limit) return limit-1;
        if (rounded < -limit) return -limit;
        return int'(rounded);
    endfunction

    function void accumulate(matrix_item t);
        if (pending || active == t.first_k || t.valid_k < 1 || t.valid_k > SIDE)
            `uvm_fatal("ORDER", "Malformed reduction")
        if (t.first_k) begin
            foreach (sums[i]) sums[i] = 0;
            wide = t.wide_out;
            shift = t.shift;
        end
        else if (wide != t.wide_out || shift != t.shift)
            `uvm_fatal("FORMAT", "Result format changed inside a reduction")

        for (int i = 0; i < SIDE; i++)
            for (int j = 0; j < SIDE; j++)
                for (int k = 0; k < t.valid_k; k++)
                    sums[i*SIDE+j] += product(
                        $signed(t.a[(i*SIDE+k)*A_BITS +: A_BITS]),
                        $signed(t.b[(k*SIDE+j)*B_BITS +: B_BITS]));
        active = !t.last_k;
        pending = t.last_k;
        pairs++;
    endfunction

    function void compare_tile(matrix_item t);
        if (!pending) `uvm_fatal("ORDER", "Unexpected result")
        foreach (sums[i]) begin
            int expected = requantize(sums[i]);
            logic signed [31:0] actual = t.c[i*32 +: 32];
            if (actual !== expected)
                `uvm_error("VALUE", $sformatf("Tile %0d C[%0d,%0d] got %0d, expected %0d",
                                             checked, i/SIDE, i%SIDE, actual, expected))
        end
        pending = 0;
        checked++;
    endfunction

    function void write(matrix_item t);
        case (t.kind)
            matrix_item::RESET: begin
                active = 0;
                pending = 0;
            end
            matrix_item::PAIR: accumulate(t);
            matrix_item::RESULT: compare_tile(t);
        endcase
    endfunction

    function void check_phase(uvm_phase phase);
        super.check_phase(phase);
        if (pending || active || checked == 0)
            `uvm_error("INCOMPLETE", "Unfinished or empty run")
        `uvm_info("CHECKED", $sformatf("%0d pairs, %0d complete tiles", pairs, checked), UVM_LOW)
    endfunction
endclass
