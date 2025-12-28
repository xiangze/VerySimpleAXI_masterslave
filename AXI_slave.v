module axi_mem_slave #(
  parameter int ADDR_W = 32,
  parameter int DATA_W = 32,
  parameter int ID_W   = 1,
  parameter int DEPTH_WORDS = 1024,           // word 数
  parameter int BASE_ADDR   = 32'h0000_0000
)(
  input  logic clk,
  input  logic rst_n,
  axi4_if #(ADDR_W, DATA_W, ID_W) axi
);

  localparam int STRB_W = DATA_W/8;
  localparam int ADDR_LSB = $clog2(STRB_W);

  logic [DATA_W-1:0] mem [0:DEPTH_WORDS-1];

  // ----------------------------
  // Write (AW/W/B)
  // ----------------------------
  logic aw_accepted, w_accepted;
  logic [ID_W-1:0]   awid_q;
  logic [ADDR_W-1:0] awaddr_q;

  // ready は簡単化のため常時 1（必要ならスロットリング可能）
  assign axi.AWREADY = 1'b1;
  assign axi.WREADY  = 1'b1;

  wire aw_hs = axi.AWVALID && axi.AWREADY;
  wire w_hs  = axi.WVALID  && axi.WREADY;

  // AW と W を独立にラッチし、両方揃ったら書く
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      aw_accepted <= 1'b0;
      w_accepted  <= 1'b0;
      awid_q      <= '0;
      awaddr_q    <= '0;

      axi.BVALID  <= 1'b0;
      axi.BID     <= '0;
      axi.BRESP   <= 2'b00;
    end else begin
      // デフォルト: B は握手で下げる
      if (axi.BVALID && axi.BREADY) begin
        axi.BVALID <= 1'b0;
      end

      if (aw_hs) begin
        aw_accepted <= 1'b1;
        awid_q      <= axi.AWID;
        awaddr_q    <= axi.AWADDR;
      end

      if (w_hs) begin
        w_accepted  <= 1'b1;
      end

      // 両方揃ったら書き込み＆B 返す
      if (aw_accepted && w_accepted && !axi.BVALID) begin
        int unsigned idx;
        idx = (awaddr_q - BASE_ADDR) >> ADDR_LSB;
        if (idx < DEPTH_WORDS) begin
          // WSTRB を反映
          for (int b = 0; b < STRB_W; b++) begin
            if (axi.WSTRB[b]) begin
              mem[idx][8*b +: 8] <= axi.WDATA[8*b +: 8];
            end
          end
          axi.BRESP <= 2'b00; // OKAY
        end else begin
          axi.BRESP <= 2'b10; // SLVERR
        end

        axi.BID     <= awid_q;
        axi.BVALID  <= 1'b1;

        aw_accepted <= 1'b0;
        w_accepted  <= 1'b0;
      end
    end
  end

  // ----------------------------
  // Read (AR/R)
  // ----------------------------
  assign axi.ARREADY = 1'b1;
  wire ar_hs = axi.ARVALID && axi.ARREADY;

  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      axi.RVALID <= 1'b0;
      axi.RID    <= '0;
      axi.RDATA  <= '0;
      axi.RRESP  <= 2'b00;
      axi.RLAST  <= 1'b1;
    end else begin
      if (axi.RVALID && axi.RREADY) begin
        axi.RVALID <= 1'b0;
      end

      if (ar_hs && !axi.RVALID) begin
        int unsigned idx;
        idx = (axi.ARADDR - BASE_ADDR) >> ADDR_LSB;

        axi.RID   <= axi.ARID;
        axi.RLAST <= 1'b1; // single beat

        if (idx < DEPTH_WORDS) begin
          axi.RDATA <= mem[idx];
          axi.RRESP <= 2'b00;
        end else begin
          axi.RDATA <= '0;
          axi.RRESP <= 2'b10;
        end

        axi.RVALID <= 1'b1;
      end
    end
  end

endmodule
