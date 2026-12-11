"use strict";

const fs = require("node:fs");
const path = require("node:path");
const vm = require("node:vm");

const args = process.argv.slice(2);
const cmdPath = args[0];
if (!cmdPath) {
  throw new Error("Missing path to Antigravity_H2_KeepAlive.cmd");
}

let logFile = "";
let stateFile = "";
const forwardArgs = [];
for (let i = 1; i < args.length; i++) {
  if (args[i] === "--log-file" && args[i + 1]) {
    logFile = args[++i];
  } else if (args[i] === "--state-file" && args[i + 1]) {
    stateFile = args[++i];
  } else {
    forwardArgs.push(args[i]);
  }
}

const telemetry = {
  pid: process.pid,
  startedAt: new Date().toISOString(),
  updatedAt: new Date().toISOString(),
  status: "starting",
  port: 18765,
  listenUrl: "",
  upstream: "",
  pingIntervalSec: 10,
  activeOrigin: "",
  lastPingMs: null,
  lastPingAt: null,
  activeStreams: 0,
  totalRequests: 0,
  okRequests: 0,
  errRequests: 0,
  reconnectCount: 0,
  lastEvent: "正在初始化保活代理...",
  lastError: "",
  pingHistory: [],
};

for (let i = 0; i < forwardArgs.length; i++) {
  if (forwardArgs[i] === "--port" && forwardArgs[i + 1]) {
    const p = Number(forwardArgs[i + 1]);
    if (Number.isFinite(p) && p > 0) telemetry.port = p;
  } else if (forwardArgs[i] === "--ping" && forwardArgs[i + 1]) {
    const s = Number(forwardArgs[i + 1]);
    if (Number.isFinite(s) && s > 0) telemetry.pingIntervalSec = s;
  }
}

let stateTimer = null;
function flushTelemetrySync() {
  if (!stateFile) return;
  if (stateTimer) {
    clearTimeout(stateTimer);
    stateTimer = null;
  }
  try {
    telemetry.updatedAt = new Date().toISOString();
    fs.mkdirSync(path.dirname(stateFile), { recursive: true });
    const tmp = `${stateFile}.tmp`;
    fs.writeFileSync(tmp, JSON.stringify(telemetry, null, 2), "utf8");
    fs.renameSync(tmp, stateFile);
  } catch {}
}

function scheduleTelemetryFlush(immediate = false) {
  if (!stateFile) return;
  if (immediate) {
    flushTelemetrySync();
    return;
  }
  if (stateTimer) return;
  stateTimer = setTimeout(() => {
    stateTimer = null;
    flushTelemetrySync();
  }, 200);
  if (typeof stateTimer.unref === "function") stateTimer.unref();
}

function stripAnsi(str) {
  return String(str || "").replace(/\x1b\[[0-9;]*m/g, "").trim();
}

function processTelemetryLine(rawLine) {
  const line = stripAnsi(rawLine);
  if (!line) return;

  let m;
  if ((m = line.match(/^上游出口\s*:\s*(.+)$/))) {
    telemetry.upstream = m[1].trim();
    scheduleTelemetryFlush(true);
    return;
  }
  if ((m = line.match(/^心跳间隔\s*:\s*每\s*(\d+)\s*秒/))) {
    telemetry.pingIntervalSec = Number(m[1]) || telemetry.pingIntervalSec;
    scheduleTelemetryFlush(false);
    return;
  }
  if ((m = line.match(/本地保活代理已监听\s+(https?:\/\/[^\s]+)/))) {
    telemetry.listenUrl = m[1];
    const portMatch = m[1].match(/:(\d+)$/);
    if (portMatch) telemetry.port = Number(portMatch[1]);
    if (telemetry.status === "starting") telemetry.status = "listening";
    telemetry.lastEvent = `已监听 ${m[1]}`;
    scheduleTelemetryFlush(true);
    return;
  }
  if ((m = line.match(/\[H2\]\s*已连接\s+([^\s(]+)/))) {
    telemetry.status = "connected";
    telemetry.activeOrigin = m[1];
    telemetry.lastEvent = `H2 已连接 ${m[1]}`;
    scheduleTelemetryFlush(true);
    return;
  }
  if ((m = line.match(/\[H2\]\s*♥?\s*PING ACK\s+([^\s(]+)\s+\((\d+)ms,\s*活跃流=(\d+)\)/))) {
    const ms = Number(m[2]);
    const streams = Number(m[3]);
    telemetry.status = "connected";
    telemetry.activeOrigin = m[1];
    telemetry.lastPingMs = ms;
    telemetry.lastPingAt = new Date().toISOString();
    telemetry.activeStreams = Number.isFinite(streams) ? streams : telemetry.activeStreams;
    telemetry.pingHistory.push(ms);
    if (telemetry.pingHistory.length > 24) {
      telemetry.pingHistory = telemetry.pingHistory.slice(-24);
    }
    telemetry.lastEvent = `PING ACK ${ms}ms · 活跃流 ${telemetry.activeStreams}`;
    scheduleTelemetryFlush(true);
    return;
  }
  if (line.includes("[REQ]")) {
    telemetry.totalRequests += 1;
    telemetry.lastEvent = line.replace(/^\[[^\]]+\]\s*/, "");
    scheduleTelemetryFlush(false);
    return;
  }
  if (line.includes("[OK ]")) {
    telemetry.okRequests += 1;
    telemetry.lastEvent = line.replace(/^\[[^\]]+\]\s*/, "");
    scheduleTelemetryFlush(false);
    return;
  }
  if (line.includes("PING 超时") || line.includes("PING 失败") || line.includes("[ERR]") || line.includes("会话异常")) {
    telemetry.status = "warning";
    if (line.includes("PING 超时") || line.includes("[ERR]")) telemetry.errRequests += 1;
    if (line.includes("销毁死连接") || line.includes("会话异常")) telemetry.reconnectCount += 1;
    telemetry.lastError = line.replace(/^\[[^\]]+\]\s*/, "");
    telemetry.lastEvent = telemetry.lastError;
    scheduleTelemetryFlush(true);
    return;
  }
  if (line.includes("[FATAL]") || line.includes("启动失败")) {
    telemetry.status = "error";
    telemetry.errRequests += 1;
    telemetry.lastError = line;
    telemetry.lastEvent = line;
    scheduleTelemetryFlush(true);
  }
}

let logFd = null;
let lineBuf = "";
function feedOutput(chunk, encoding) {
  const buf = Buffer.isBuffer(chunk)
    ? chunk
    : Buffer.from(String(chunk), typeof encoding === "string" ? encoding : "utf8");
  if (logFd !== null) {
    try {
      fs.writeSync(logFd, buf);
    } catch {}
  }
  if (stateFile) {
    lineBuf += buf.toString("utf8");
    const parts = lineBuf.split(/\r?\n/);
    lineBuf = parts.pop() || "";
    for (const part of parts) {
      processTelemetryLine(part);
    }
  }
}

if (logFile || stateFile) {
  if (logFile) {
    fs.mkdirSync(path.dirname(logFile), { recursive: true });
    try {
      const st = fs.statSync(logFile);
      if (st.size > 2 * 1024 * 1024) {
        fs.renameSync(logFile, `${logFile}.prev`);
      }
    } catch {}
    logFd = fs.openSync(logFile, "w");
    const stamp = new Date().toISOString().replace("T", " ").slice(0, 19);
    fs.writeSync(logFd, `\n===== [${stamp}] 启动托盘保活代理 =====\n`);
  }
  if (stateFile) {
    flushTelemetrySync();
  }

  process.stdout.write = (chunk, encoding, cb) => {
    feedOutput(chunk, encoding);
    if (typeof encoding === "function") encoding();
    else if (typeof cb === "function") cb();
    return true;
  };
  process.stderr.write = (chunk, encoding, cb) => {
    feedOutput(chunk, encoding);
    if (typeof encoding === "function") encoding();
    else if (typeof cb === "function") cb();
    return true;
  };
  process.on("uncaughtException", (err) => {
    const msg = `[FATAL] ${err && err.stack ? err.stack : err}\n`;
    feedOutput(msg, "utf8");
    telemetry.status = "error";
    telemetry.lastError = String(err && err.message ? err.message : err);
    flushTelemetrySync();
    process.exit(1);
  });
  process.on("unhandledRejection", (err) => {
    const msg = `[FATAL] ${err && err.stack ? err.stack : err}\n`;
    feedOutput(msg, "utf8");
    telemetry.status = "error";
    telemetry.lastError = String(err && err.message ? err.message : err);
    flushTelemetrySync();
    process.exit(1);
  });
  process.on("exit", () => {
    if (lineBuf) processTelemetryLine(lineBuf);
    if (telemetry.status !== "error") telemetry.status = "stopped";
    flushTelemetrySync();
  });
}

const src = fs.readFileSync(cmdPath, "utf8");
const marker = "\n//@@NODE_JS_START@@";
const idx = src.indexOf(marker);
if (idx < 0) {
  throw new Error("NODE_JS_START marker missing in " + cmdPath);
}

process.argv = [process.argv[0], cmdPath, ...forwardArgs];

vm.runInThisContext(
  `(function(require,__filename,__dirname){${src.slice(idx + marker.length)}\n})`,
  { filename: cmdPath }
)(require, cmdPath, path.dirname(cmdPath));
