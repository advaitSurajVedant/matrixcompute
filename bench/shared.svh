    end else if (CORE == 1) begin : shared
        // W4A8 only. Reconstruct the eight positive weight products once per
        // row. The low three bits of the magnitude map -8 to index zero.
        logic [63:0] bp [0:3];
        always_ff @(posedge clk) begin
            bp[0] <= b_row;
            for (integer d = 1; d < 4; d = d+1) bp[d] <= bp[d-1];
        end
        for (genvar i = 0; i < ROWS; i = i+1) begin : rows
            wire [9:0] a_log;
            wire negative, zero;
            log_encode #(.BITS(8), .DIRECT(1)) enc (
                .clk(clk), .value(a_col[8*i +: 8]), .high(1'b0),
                .q(a_log), .negative(negative), .zero(zero)
            );
            wire signed [11:0] candidates [0:7];
            for (genvar m = 0; m < 8; m = m+1) begin : products
                localparam [7:0] MAG = m == 0 ? 8 : m;
                wire [9:0] b_log;
                matrix_log7 enc (.addr(MAG), .data(b_log));
                wire [31:0] value;
                log_direct mul (.clk(clk), .a_log(a_log), .b_log(b_log),
                    .negative(negative), .zero(zero), .term(value));
                assign candidates[m] = value[11:0];
            end
            for (genvar j = 0; j < 16; j = j+1) begin : weights
                wire [3:0] b = bp[3][4*j +: 4];
                wire [2:0] index = b[3] ? -b[2:0] : b[2:0];
                wire signed [11:0] selected = candidates[index];
                logic signed [11:0] product;
                always_ff @(posedge clk)
                    product <= b == 0 ? 12'sd0 : (b[3] ? -selected : selected);
                assign row_terms[i][j*32 +: 32] = {{20{product[11]}}, product};
            end
        end
