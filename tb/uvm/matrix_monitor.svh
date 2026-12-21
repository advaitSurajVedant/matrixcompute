// Sample rising-edge transfers and send a fresh item to the scoreboard for each
// handshake or reset. Track tile shapes, output formats and backpressure.
class matrix_monitor extends uvm_monitor;
    `uvm_component_utils(matrix_monitor)
    virtual matrix_if bus;
    uvm_analysis_port #(matrix_item) observed;

    covergroup tiles with function sample(bit first_k, bit last_k, int valid_k,
                                         bit wide_out, int shift);
        reduction: coverpoint {first_k, last_k};
        length: coverpoint valid_k {
            bins single = {1};
            bins partial = {[2:15]};
            bins full = {16};
        }
        width: coverpoint wide_out;
        scaling: coverpoint shift iff (!wide_out) {
            bins clamp_only = {0};
            bins round_shift = {[1:30]};
            bins maximum = {31};
        }
        cross width, reduction;
    endgroup

    covergroup flow with function sample(bit wait_input, bit wait_output);
        input_stall: coverpoint wait_input;
        output_stall: coverpoint wait_output;
    endgroup

    function new(string name, uvm_component parent);
        super.new(name, parent);
        observed = new("observed", this);
        tiles = new();
        flow = new();
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual matrix_if)::get(this, "", "bus", bus))
            `uvm_fatal("CFG", "Monitor has no virtual interface")
    endfunction

    task run_phase(uvm_phase phase);
        matrix_item t;
        bit in_reset = 0;
        bit expecting_result = 0;
        forever begin
            @(posedge bus.clk);
            if (bus.rst) begin
                if (!in_reset) begin
                    t = matrix_item::type_id::create("reset_item");
                    t.kind = matrix_item::RESET;
                    observed.write(t);
                end
                in_reset = 1;
                expecting_result = 0;
                continue;
            end
            in_reset = 0;
            if (bus.present !== 1'b1 || $isunknown({bus.in_ready, bus.out_valid}))
                `uvm_fatal("PROTOCOL", "Core missing or handshake unknown")
            flow.sample(bus.in_valid && !bus.in_ready, bus.out_valid && !bus.out_ready);
            // A new reduction can start on the edge that retires the old C.
            if (bus.out_valid && !expecting_result)
                `uvm_fatal("PROTOCOL", "Result asserted outside a completed reduction")
            if (bus.out_valid && bus.out_ready) begin
                t = matrix_item::type_id::create("result");
                t.kind = matrix_item::RESULT;
                t.c = bus.c_tile;
                expecting_result = 0;
                observed.write(t);
            end
            if (bus.in_valid && bus.in_ready) begin
                t = matrix_item::type_id::create("pair");
                t.a = bus.a_tile;
                t.b = bus.b_tile;
                t.first_k = bus.first_k;
                t.last_k = bus.last_k;
                t.valid_k = bus.valid_k;
                t.wide_out = bus.wide_out;
                t.shift = bus.shift;
                expecting_result = t.last_k;
                tiles.sample(t.first_k, t.last_k, t.valid_k, t.wide_out, t.shift);
                observed.write(t);
            end
        end
    endtask
endclass
