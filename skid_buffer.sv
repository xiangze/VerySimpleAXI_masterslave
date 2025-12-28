module skid_buffer #(
  parameter int W = 32)(
  input  logic         clk,
  input  logic         rst_n,

  input  logic [W-1:0]  s_data,
  input  logic          s_valid,
  output logic          s_ready,

  output logic [W-1:0]  m_data,
  output logic          m_valid,
  input  logic          m_ready
);

  logic [W-1:0] hold_data;
  logic         hold_valid;

  // 出力は「hold があれば hold、なければ入力直結」
  always_comb begin
    if (hold_valid) begin
      m_data  = hold_data;
      m_valid = 1'b1;
      s_ready = 1'b0;           // hold 使用中は上流止める（1要素スkid）
    end else begin
      m_data  = s_data;
      m_valid = s_valid;
      s_ready = m_ready;        // downstream が ready なら upstream も受ける
    end
  end

  // hold 生成条件:
  // 「入力 valid だが downstream が ready でない」→ 退避して次へ
  always_ff @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
      hold_valid <= 1'b0;
      hold_data  <= '0;
    end else begin
      // hold が空で、今サイクルに s_valid & !m_ready なら退避
      if (!hold_valid && s_valid && !m_ready) begin
        hold_valid <= 1'b1;
        hold_data  <= s_data;
      end
      // hold があり、downstream が受けたらクリア
      else if (hold_valid && m_ready) begin
        hold_valid <= 1'b0;
      end
    end
  end

endmodule
