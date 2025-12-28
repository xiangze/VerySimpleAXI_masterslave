module axi_add_master_out2 #(
  parameter int ADDR_W = 32,
  parameter int DATA_W = 32,
  parameter int ID_W   = 1,             // outstanding=2 なら ID は 1bit(0/1) で十分
  parameter int BASE_ADDR = 32'h0000_0000,
  parameter int STRIDE    = (DATA_W/8)
)(
  input  logic clk,
  input  logic rst_n,

  // 入力: a,b を同時に受理（同一 valid/ready で扱う簡易ストリーミング）
  input  logic [DATA_W-1:0] in_a,
  input  logic [DATA_W-1:0] in_b,
  input  logic              in_valid,
  output logic              in_ready,

  axi4_if #(ADDR_W, DATA_W, ID_W) axi
);

  // ----------------------------
  // outstanding 管理（最大2）
  // ----------------------------
  logic [1:0] out_cnt;   // 0..2
  logic       id_next;   // 次に使う ID（0/1 トグル）
  logic [ADDR_W-1:0] wr_addr;

  // B 応答は常に受理する
  assign axi.BREADY = 1'b1;

  // B ハンドシェイク
  wire b_hs = axi.BVALID && axi.BREADY;

  // ----------------------------
  // AW/W の「生成側」信号（skid の入力側）
  // ----------------------------
  typedef struct packed {
    logic [ID_W-1:0]   id;
    logic [ADDR_W-1:0] addr;
    logic [7:0]        len;
    logic [2:0]        size;
    logic [1:0]        burst;
  } aw_t;

  localparam int AW_W = $bits(aw_t);

  aw_t aw_s;
  logic aw_s_valid, aw_s_ready;

  logic [DATA_W-1:0] w_s_data;
  logic [DATA_W/8-1:0] w_s_strb;
  logic w_s_last;
  logic w_s_valid, w_s_ready;

  // ----------------------------
  // skid buffer の出力側 → AXI
  // ----------------------------
  aw_t aw_m;
  logic aw_m_valid, aw_m_ready;

  logic [DATA_W-1:0] w_m_data;
  logic [DATA_W/8-1:0] w_m_strb;
  logic w_m_last;
  logic w_m_valid, w_m_ready;

  // AXI ready
  assign aw_m_ready = axi.AWREADY;
  assign w_m_ready  = axi.WREADY;

  // skid buffer inst
  skid_buffer #(.W(AW_W)) u_skid_aw (
    .clk(clk), .rst_n(rst_n),
    .s_data (aw_s),
    .s_valid(aw_s_valid),
    .s_ready(aw_s_ready),
    .m_data (aw_m),
    .m_valid(aw_m_valid),
    .m_ready(aw_m_ready)
  );

  skid_buffer #(.W(DATA_W + (DATA_W/8) + 1)) u_skid_w (
    .clk(clk), .rst_n(rst_n),
    .s_data ({w_s_last, w_s_strb, w_s_data}),
    .s_valid(w_s_valid),
    .s_ready(w_s_ready),
    .m_data ({w_m_last, w_m_strb, w_m_data}),
    .m_valid(w_m_valid),
    .m_ready(w_m_ready)
  );

  // skid 出力を AXI に接続
  assign axi.AWVALID = aw_m_valid;
  assign axi.AWID    = aw_m.id;
  assign axi.AWADDR  = aw_m.addr;
  assign axi.AWLEN   = aw_m.len;
  assign axi.AWSIZE  = aw_m.size;
  assign axi.AWBURST = aw_m.burst;

  assign axi.WVALID  = w_m_valid;
  assign axi.WDATA   = w_m_data;
  assign axi.WSTRB   = w_m_strb;
  assign axi.WLAST   = w_m_last;

  // ハンドシェイク（skid 出力側での成立）
  wire aw_hs = axi.AWVALID && axi.AWREADY;
  wire w_hs  = axi.WVALID  && axi.WREADY;

  // 単発 write なので AW と W は同一トランザクションとして同時成立を要求
  // ※ 実システムでは分離もあるが、ここでは設計を明確化
  wire issue_hs = aw_hs && w_hs;

  // ----------------------------
  // 入力受理条件
  //  - outstanding < 2
  //  - skid の入力側が受けられる（AW/W 両方 ready）
  //  - in_valid
  // ----------------------------
  wire can_issue = (out_cnt < 2) && aw_s_ready && w_s_ready;

  assign in_ready = can_issue;

  // AW/W 生成（in_valid & in_ready の時に 1 取引を作る）
  always_comb begin
    aw_s_valid = in_valid && in_ready;
    w_s_valid  = in_valid && in_ready;

    aw_s.id    = id_next[ID_W-1:0];
    aw_s.addr  = wr_addr;
    aw_s.len   = 8'd0;                    // single beat
    aw_s.size  = $clog2(DATA_W/8);        // bytes per beat
    aw_s.burst = 2'b01;                   // INCR

    // sum を書く
    w_s_data = in_a + in_b;
    w_s_strb = { (DATA_W/8){1'b1} };
    w_s_last = 1'b1;
  end

  // ----------------------------
  // 状態更新
  //  - issue_hs: 実際に AXI に出た（AW/W成立）
  //  - b_hs: 応答で outstanding 減
  // ----------------------------
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      out_cnt <= 2'd0;
      id_next <= '0;
      wr_addr <= BASE_ADDR[ADDR_W-1:0];
    end else begin
      // まず B 応答
      if (b_hs) begin
        if (out_cnt != 0) out_cnt <= out_cnt - 1'b1;
      end

      // 次に発行（同サイクルに B と issue があり得るので相殺される）
      if (issue_hs) begin
        out_cnt <= out_cnt + 1'b1;
        id_next <= ~id_next;
        wr_addr <= wr_addr + STRIDE[ADDR_W-1:0];
      end
    end
  end

  // 未使用 read チャネルは無効化（必要なら拡張）
  assign axi.ARVALID = 1'b0;
  assign axi.ARID    = '0;
  assign axi.ARADDR  = '0;
  assign axi.ARLEN   = 8'd0;
  assign axi.ARSIZE  = $clog2(DATA_W/8);
  assign axi.ARBURST = 2'b01;
  assign axi.RREADY  = 1'b1;

endmodule
