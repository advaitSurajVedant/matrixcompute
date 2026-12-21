// Drive each pair on a falling edge and hold it until a rising-edge handshake.
// After the last pair, apply the requested output stalls before accepting C.
class matrix_driver extends uvm_driver #(matrix_item);
    `uvm_component_utils(matrix_driver)
    virtual matrix_if bus;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        if (!uvm_config_db#(virtual matrix_if)::get(this, "", "bus", bus))
            `uvm_fatal("CFG", "Driver has no virtual interface")
    endfunction

    task reset_bus();
        bus.rst = 1;
        bus.in_valid = 0;
        bus.out_ready = 0;
        repeat (3) @(negedge bus.clk);
        bus.rst = 0;
    endtask

    task send_pair(matrix_item t);
        repeat (t.gap) @(negedge bus.clk);
        bus.a_tile = t.a;
        bus.b_tile = t.b;
        bus.first_k = t.first_k;
        bus.last_k = t.last_k;
        bus.valid_k = t.valid_k;
        bus.wide_out = t.wide_out;
        bus.shift = t.shift;
        bus.in_valid = 1;
        do @(posedge bus.clk); while (bus.in_ready !== 1'b1);
        @(negedge bus.clk);
        bus.in_valid = 0;
    endtask

    task take_result(int unsigned stall);
        if (stall != 0) begin
            do @(posedge bus.clk); while (bus.out_valid !== 1'b1);
            repeat (stall) @(negedge bus.clk);
        end
        bus.out_ready = 1;
        do @(posedge bus.clk); while (bus.out_valid !== 1'b1);
        @(negedge bus.clk);
        bus.out_ready = 0;
    endtask

    task run_phase(uvm_phase phase);
        reset_bus();
        forever begin
            seq_item_port.get_next_item(req);
            if (req.kind == matrix_item::RESET) begin
                repeat (5) @(negedge bus.clk);
                reset_bus();
            end else begin
                send_pair(req);
                if (req.last_k) take_result(req.stall);
            end
            seq_item_port.item_done();
        end
    endtask
endclass
