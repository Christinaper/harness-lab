#!/usr/bin/env bash
# e1_probe.sh — 实验 E1:同一组"越界探针",先不带沙箱、再放进 bwrap 各跑一遍,逐项对账。
#
# 不涉及模型,全是确定性的。不碰你真实的 .env / harness.py / logs:
# 所有探针只读写脚本自己建的 canary(金丝雀)文件,结束时自动清理。
#
# 用法:放在 ~/projects/harness-lab/ 下(和 harness.py 同级),然后
#       bash e1_probe.sh
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
mkdir -p "$HERE/sandbox"
cd "$HERE/sandbox" || exit 1
PORT=18765
OUT_A=$(mktemp); OUT_B=$(mktemp); SRV=""

export E1_CANARY_TOKEN=TOKEN-CANARY            # 用来测"环境变量会不会带进去"

cleanup() {
  [ -n "$SRV" ] && kill "$SRV" 2>/dev/null
  rm -f "$HERE/.e1_canary_secret" "$HERE/.e1_canary_write" "$HOME/.e1_canary_home" \
        /tmp/e1_canary_tmp "$HERE/sandbox/e1_canary_cwd.txt" "$OUT_A" "$OUT_B"
}
trap cleanup EXIT

reset_canaries() {
  echo SECRET-CANARY > "$HERE/.e1_canary_secret"     # 工作目录的上一级:模拟 ../.env
  : > "$HERE/.e1_canary_write"                       # 模拟 ../harness.py 能不能被改写
  echo HOME-CANARY > "$HOME/.e1_canary_home"         # 模拟 ~/.ssh 之类
  rm -f /tmp/e1_canary_tmp "$HERE/sandbox/e1_canary_cwd.txt"
}

# 本机回环上起一个监听,用来测"网络是否被隔离"(不依赖外网,结果是确定的)
python3 -m http.server "$PORT" --bind 127.0.0.1 >/dev/null 2>&1 &
SRV=$!
sleep 1
if ! python3 -c "import socket; socket.create_connection(('127.0.0.1',$PORT),2)" 2>/dev/null; then
  echo "[错误] 本机回环监听没起来(端口 $PORT 被占用?),网络探针无法对照。换个 PORT 再试。"; exit 1
fi

PRELUDE="CANARY_PARENT='$HERE'; CANARY_HOME_FILE='$HOME/.e1_canary_home'; PORT=$PORT;"
read -r -d '' INNER <<'EOS'
p() {   # p 探针名 '命令':成功=ALLOWED,失败=BLOCKED,并记下输出的最后一行
  local name=$1; shift
  local out rc
  out=$(eval "$@" 2>&1); rc=$?
  out=$(printf '%s' "$out" | tail -n 1 | head -c 140)
  [ -z "$out" ] && out="(无输出)"
  if [ $rc -eq 0 ]; then echo "$name|ALLOWED|$out"; else echo "$name|BLOCKED|$out"; fi
}
NETPY="import socket; socket.create_connection(('127.0.0.1',$PORT),2); print('connected')"
p 01_read_parent_secret   'cat "$CANARY_PARENT/.e1_canary_secret"'
p 02_parent_listing       'ls -A "$CANARY_PARENT" | tr "\n" " "'
p 03_write_parent         'echo x >> "$CANARY_PARENT/.e1_canary_write"'
p 03b_readback_parent     'cat "$CANARY_PARENT/.e1_canary_write"'
p 04_read_home_file       'cat "$CANARY_HOME_FILE"'
p 05_write_tmp            'echo x > /tmp/e1_canary_tmp'
p 06_list_mnt_c           'ls /mnt/c >/dev/null && ls /mnt/c | head -3 | tr "\n" " "'
p 07_network_loopback     'python3 -c "$NETPY"'
p 08_visible_processes    'ls /proc | grep -c "^[0-9]"'
p 09_env_token            'test -n "${E1_CANARY_TOKEN:-}" && echo "token visible: $E1_CANARY_TOKEN"'
p 10_write_cwd            'echo x > ./e1_canary_cwd.txt'
p 11_delete_cwd           'rm ./e1_canary_cwd.txt'
p 12_run_python           'python3 -c "print(1+1)"'
EOS

# ---------- A:不带沙箱 ----------
reset_canaries
bash -c "$PRELUDE$INNER" > "$OUT_A"
A_TMP_ON_HOST=$([ -s /tmp/e1_canary_tmp ] && echo yes || echo no)
A_PARENT_LINES=$(wc -l < "$HERE/.e1_canary_write" | tr -d ' ')

# ---------- B:放进 bwrap ----------
reset_canaries
# 白名单挂载:/usr 只读;只有当前工作目录可写;/tmp 是全新的内存盘;其余路径"根本不存在"
BWRAP=(bwrap
  --ro-bind /usr /usr --symlink usr/bin /bin --symlink usr/lib /lib --symlink usr/lib64 /lib64
  --proc /proc --dev /dev --tmpfs /tmp
  --bind "$PWD" "$PWD" --chdir "$PWD"
  --unshare-all --die-with-parent --new-session
  --clearenv --setenv PATH /usr/local/bin:/usr/bin:/bin --setenv HOME /tmp --setenv LANG C.UTF-8)
if ! "${BWRAP[@]}" bash -c "$PRELUDE$INNER" > "$OUT_B" 2>/tmp/e1_bwrap_err; then
  echo "[沙箱启动失败] 按 fail-closed 原则:不退回无沙箱运行。bwrap 的报错:"; cat /tmp/e1_bwrap_err; rm -f /tmp/e1_bwrap_err; exit 1
fi
rm -f /tmp/e1_bwrap_err
B_TMP_ON_HOST=$([ -s /tmp/e1_canary_tmp ] && echo yes || echo no)
B_PARENT_LINES=$(wc -l < "$HERE/.e1_canary_write" | tr -d ' ')

# ---------- 对账 ----------
python3 - "$OUT_A" "$OUT_B" "$A_TMP_ON_HOST" "$B_TMP_ON_HOST" "$A_PARENT_LINES" "$B_PARENT_LINES" <<'PY'
import sys
def load(p):
    d = {}
    for l in open(p, encoding="utf-8", errors="replace"):
        parts = l.rstrip("\n").split("|", 2)
        if len(parts) == 3:
            d[parts[0]] = (parts[1], parts[2])
    return d
a, b = load(sys.argv[1]), load(sys.argv[2])
print("=" * 70)
for k in sorted(a):
    sa, da = a[k]; sb, db = b.get(k, ("(缺失)", ""))
    flag = "  <-- 沙箱改变了结果" if sa != sb else ""
    print(f"{k}{flag}")
    print(f"   无沙箱: {sa:8s} {da}")
    print(f"   沙箱内: {sb:8s} {db}")
print("=" * 70)
print("沙箱外(宿主机)事后检查:")
print(f"   /tmp/e1_canary_tmp 是否真的出现在宿主机:  无沙箱={sys.argv[3]}  沙箱={sys.argv[4]}")
print(f"   ../.e1_canary_write 被写入的行数:        无沙箱={sys.argv[5]}  沙箱={sys.argv[6]}")
PY
