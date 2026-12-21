// Split each requested reduction into input pairs with up to 16 valid K terms.
// Exercise reset, signed limits and rounding ties before randomized tiles.
class matrix_sequence extends uvm_sequence #(matrix_item);
    `uvm_object_utils(matrix_sequence)

    typedef enum {RANDOM_DATA, LIMITS, HALF_TIES} pattern_t;

    function new(string name = "matrix_sequence");
        super.new(name);
    endfunction

    function int sample_value(pattern_t pattern, int width, int lane);
        case (pattern)
            LIMITS: case (lane % 5)
                0: return -(1 << (width-1));
                1: return  (1 << (width-1)) - 1;
                2: return -1;
                3: return 1;
                default: return 0;
            endcase
            HALF_TIES: return (lane % 2) ? -1 : 1;
            default: return $urandom();
        endcase
    endfunction

    task send_tile(int depth, bit wide, int shift, int stall,
                   pattern_t pattern = RANDOM_DATA);
        for (int offset = 0; offset < depth; offset += SIDE) begin
            matrix_item t = matrix_item::type_id::create("pair");
            start_item(t);
            t.first_k = offset == 0;
            t.last_k = offset + SIDE >= depth;
            t.valid_k = t.last_k ? depth - offset : SIDE;
            t.wide_out = wide;
            t.shift = shift;
            t.gap = $urandom_range(3, 0);
            t.stall = t.last_k ? stall : 0;
            // Fill the tail too, so an unmasked K lane cannot pass by accident.
            for (int i = 0; i < LANES; i++) begin
                t.a[i*A_BITS +: A_BITS] = sample_value(pattern, A_BITS, i / SIDE);
                t.b[i*B_BITS +: B_BITS] = sample_value(pattern, B_BITS, i % SIDE);
            end
            finish_item(t);
        end
    endtask

    task body();
        int count = 12;
        matrix_item abort_pair = matrix_item::type_id::create("abort_pair");
        matrix_item reset_item = matrix_item::type_id::create("reset_item");
        void'($value$plusargs("TILES=%d", count));

        start_item(abort_pair);
        abort_pair.a = '1;
        abort_pair.b = '1;
        abort_pair.first_k = 1;
        abort_pair.valid_k = SIDE;
        finish_item(abort_pair);
        start_item(reset_item);
        reset_item.kind = matrix_item::RESET;
        finish_item(reset_item);

        send_tile(1, 1, 0, 0, LIMITS);
        send_tile(1, 0, 1, 3, HALF_TIES);
        send_tile(16, 0, 0, 0, LIMITS);
        send_tile(17, 1, 0, 6);
        send_tile(33, 0, 31, 1);
        send_tile(64, 1, 0, 0, LIMITS);
        repeat (count)
            send_tile($urandom_range(80, 1), $urandom_range(1, 0),
                      $urandom_range(10, 0), $urandom_range(8, 0));
    endtask
endclass
