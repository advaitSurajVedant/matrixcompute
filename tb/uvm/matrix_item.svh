// One input tile pair, output tile or reset. The driver uses gap and stall to
// time transfers, while the monitor records what the DUT actually accepted.
class matrix_item extends uvm_sequence_item;
    `uvm_object_utils(matrix_item)

    typedef enum {PAIR, RESULT, RESET} kind_t;
    kind_t kind = PAIR;
    a_tile_t a;
    b_tile_t b;
    c_tile_t c;
    bit first_k, last_k, wide_out;
    bit [4:0] valid_k, shift;
    int unsigned gap, stall;

    function new(string name = "matrix_item");
        super.new(name);
    endfunction
endclass
