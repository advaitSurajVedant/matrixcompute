// Route sequence items to the driver and observed transfers to the scoreboard.
class matrix_env extends uvm_env;
    `uvm_component_utils(matrix_env)
    uvm_sequencer #(matrix_item) seqr;
    matrix_driver driver;
    matrix_monitor monitor;
    matrix_scoreboard scoreboard;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        seqr = new("seqr", this);
        driver = matrix_driver::type_id::create("driver", this);
        monitor = matrix_monitor::type_id::create("monitor", this);
        scoreboard = matrix_scoreboard::type_id::create("scoreboard", this);
    endfunction

    function void connect_phase(uvm_phase phase);
        super.connect_phase(phase);
        driver.seq_item_port.connect(seqr.seq_item_export);
        monitor.observed.connect(scoreboard.observed);
    endfunction
endclass

// Run the sequence, allow the final result to drain and fail on UVM errors.
class matrix_test extends uvm_test;
    `uvm_component_utils(matrix_test)
    matrix_env env;

    function new(string name, uvm_component parent);
        super.new(name, parent);
    endfunction

    function void build_phase(uvm_phase phase);
        super.build_phase(phase);
        env = matrix_env::type_id::create("env", this);
    endfunction

    task run_phase(uvm_phase phase);
        matrix_sequence seq = matrix_sequence::type_id::create("seq");
        phase.raise_objection(this);
        seq.start(env.seqr);
        repeat (3) @(posedge env.monitor.bus.clk);
        if (env.monitor.bus.out_valid !== 1'b0)
            `uvm_error("DRAIN", "Unexpected result after last tile")
        phase.drop_objection(this);
    endtask

    function void report_phase(uvm_phase phase);
        uvm_report_server server = uvm_report_server::get_server();
        super.report_phase(phase);
        if (server.get_severity_count(UVM_ERROR) || server.get_severity_count(UVM_FATAL))
            $fatal(1, "UVM verification failed");
    endfunction
endclass
