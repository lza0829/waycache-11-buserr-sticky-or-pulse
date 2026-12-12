`include "waycache_defs.vh"

// 下级慢存总线守望单元：监测总线错误应答与握手等待超时，提供异常计数与告警灯
//
// 告警灯保持规则由 LAMP_PULSE_MODE 选择：
//   0 = 粘住至清除（sticky）：收到报错应答或握手超时后 err_lamp 持续点亮，
//       直至 err_clear 显式清除；期间后续总线拍恢复正常应答也绝不自熄。
//   1 = 只闪当拍（pulse）：err_lamp 仅在报错应答（或超时判定）当拍点亮，
//       跨入下一拍即自行熄灭，不保留常亮报错痕迹。
//
// err_sticky 始终记录“是否发生过异常且尚未清除”，供联检口径比对；
// err_rsp_count 只统计下级慢存“错误应答”拍次，不把握手超时撤退计入，
// 是总线守望页与慢存回填页统一的报错应答计数口径。
module bus_watchdog #(
    parameter LAMP_PULSE_MODE = 1'b0
)(
    input  wire        clk,
    input  wire        rst_n,
    input  wire        bus_waiting,
    input  wire        bus_progress,
    input  wire        bus_err_in,
    input  wire        err_clear,
    input  wire [15:0] timeout_limit,

    output wire        timeout_hit,
    output reg         err_sticky,
    output reg         err_timeout,
    output reg  [15:0] err_count,
    output wire        err_lamp,
    output reg  [15:0] err_rsp_count
);
    reg  [15:0] wait_cycles;
    reg         lamp_sticky_q;
    wire [15:0] eff_limit;

    assign eff_limit   = (timeout_limit == 16'd0) ? `WC_WATCHDOG_LIMIT : timeout_limit;
    assign timeout_hit = bus_waiting && !bus_progress && (wait_cycles >= eff_limit);

    // 粘住形态：当拍异常立即点亮，此后由保持寄存器维持；
    // 只闪形态：直接取当拍异常，当拍亮、下一拍即灭
    assign err_lamp = LAMP_PULSE_MODE
                    ? (bus_err_in || timeout_hit)
                    : (lamp_sticky_q || bus_err_in || timeout_hit);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wait_cycles   <= 16'd0;
            err_sticky    <= 1'b0;
            err_timeout   <= 1'b0;
            err_count     <= 16'd0;
            lamp_sticky_q <= 1'b0;
            err_rsp_count <= 16'd0;
        end else begin
            if (!bus_waiting || bus_progress) begin
                wait_cycles <= 16'd0;
            end else if (wait_cycles < 16'hFFFF) begin
                wait_cycles <= wait_cycles + 16'd1;
            end

            // 新异常优先于同拍清除：清除只抹旧残留，不得吞掉当拍新到的报错应答
            if (bus_err_in || timeout_hit) begin
                err_sticky <= 1'b1;
                if (timeout_hit) begin
                    err_timeout <= 1'b1;
                end
                if (bus_err_in) begin
                    err_rsp_count <= err_rsp_count + 16'd1;
                end
                if (err_count < 16'hFFFF) begin
                    err_count <= err_count + 16'd1;
                end
            end else if (err_clear) begin
                err_sticky  <= 1'b0;
                err_timeout <= 1'b0;
            end

            // 粘住至清除：点亮后只认显式清除，正常应答拍不得自行熄灭
            if (bus_err_in || timeout_hit) begin
                lamp_sticky_q <= 1'b1;
            end else if (err_clear) begin
                lamp_sticky_q <= 1'b0;
            end
        end
    end
endmodule
