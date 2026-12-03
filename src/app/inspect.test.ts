// 試し取得（--dry-run）の試験。本文の行（--show-text。計画の D17）と、アカウントの取得の間の待ちと止め
// （計画 2026-12-03-add-x-accounts の V9。ADR 0006）。取得・待ち・時刻は偽物に差し替える。
import { test } from "node:test";
import assert from "node:assert/strict";
import { inspect } from "./inspect.ts";
import {
  fakePost,
  FETCH_FAILURE_KINDS,
  fetched,
  fetchFailed,
  gapsBetweenAccounts,
  harness,
  sleepsAfterLastFetch,
  sleepsBeforeFirstFetch,
  traceFetchesAndSleeps,
} from "./fakes.ts";
import { FETCH_INTERVAL_MS, INTERRUPTED_CODE } from "./retry.ts";
import { fetchFailureLine } from "../domain/message.ts";
import type { FetchFailureKind } from "../domain/message.ts";

const TEXT = 'Run `claude --help` with @claudeai\nand read "https://www.anthropic.com/news" #AI';

test("D17: --show-text が無ければ本文の行を出さない（既定の出力は変わらない）", async () => {
  const h = harness({ fetch: { AnthropicAI: fetched([fakePost(2, { text: TEXT }), fakePost(1)]) } });
  assert.equal(await inspect(h.deps), 0);
  assert.equal(h.lines.length, 5);
  assert.ok(!h.lines.some((l) => l.startsWith("本文=")));
  assert.deepEqual(h.translator.calls, []);
});

test("D17: --show-text のときは、各ポストの行の次に、本文を JSON の文字列の形にした 1 行を出す。翻訳も投稿も記録もしない", async () => {
  const h = harness({ fetch: { AnthropicAI: fetched([fakePost(2, { text: TEXT }), fakePost(1)]) } });
  assert.equal(await inspect({ ...h.deps, showText: true }), 0);
  assert.equal(h.lines[0], "@AnthropicAI");
  assert.match(h.lines[1] ?? "", /^2 .* 種類=通常/);
  assert.equal(h.lines[2], `本文=${JSON.stringify(TEXT)}`);
  // 本文の改行で行が分かれない
  assert.ok(!(h.lines[2] ?? "").includes("\n"));
  assert.match(h.lines[3] ?? "", /^1 .* 種類=通常/);
  assert.equal(h.lines[4], '本文="本文 1"');
  assert.deepEqual(h.lines.slice(5), ["取得: 並びの終わりまで取得した", "X への要求の回数: 2"]);
  assert.deepEqual(h.translator.calls, []);
  assert.deepEqual(h.poster.attempts, []);
  assert.deepEqual(h.record.writes, []);
});

// ---- アカウントの取得の間の待ちと、試し取得の止め（計画 2026-12-03-add-x-accounts の V9） ----

const ABC = ["A", "B", "C"];
/** 1 回の取得にかかる偽物の時間。取得の終わりから数えているか（始まりからではないか）を見分けるため、0 にしない。 */
const FETCH_MS = 2_500;
/** ポストの無いアカウントの取得に成功したときの行（偽物の取得は、決めていないアカウントにポストの無い結果を返す）。 */
const okLines = (account: string) => [`@${account}`, "取得: 並びの終わりまで取得した", "X への要求の回数: 2"];
/** 取得に失敗したアカウントの行（失敗の 1 行と要求の回数の行）。 */
const failedLines = (account: string, kind: FetchFailureKind) => [fetchFailureLine([{ account, kind }]), "X への要求の回数: 1"];
/** 投稿しない取得を止める失敗の種類（対象のアカウントの失敗のほかのすべて）。 */
const STOPPING_KINDS: readonly FetchFailureKind[] = FETCH_FAILURE_KINDS.filter((k) => k !== "target-unavailable");
/** A・B・C の 3 件で、取得の間に待ちの長さちょうどを待ったときの、取得と取得の間（B と C の前）。 */
const PACED_ABC = [
  { account: "B", sleeps: [FETCH_INTERVAL_MS], elapsed: FETCH_INTERVAL_MS },
  { account: "C", sleeps: [FETCH_INTERVAL_MS], elapsed: FETCH_INTERVAL_MS },
];

test("V9（取得の間の待ち）: 試し取得 (1) 1 件目の前には待たず、前の取得の終わりから待ちの長さだけ待ち、最後の取得の後には待たない", async () => {
  const h = harness({ accounts: ABC });
  const trace = traceFetchesAndSleeps(h, FETCH_MS);
  assert.equal(await inspect(h.deps), 0);
  assert.deepEqual(h.fetcher.calls, ABC);
  assert.deepEqual(sleepsBeforeFirstFetch(trace), []);
  assert.deepEqual(gapsBetweenAccounts(trace, ABC), PACED_ABC);
  assert.deepEqual(sleepsAfterLastFetch(trace), []);
  assert.deepEqual(h.lines, [...okLines("A"), ...okLines("B"), ...okLines("C")]);
});

test("V9（取得の間の待ち）: 試し取得 (3) 前の取得の終わりから待ちの長さを超えていれば、待たずに次を取得する", async () => {
  const slowMs = FETCH_INTERVAL_MS + 2_000;
  const h = harness({ accounts: ABC });
  const trace = traceFetchesAndSleeps(h, FETCH_MS);
  // A の結果の行を出すのに、待ちの長さより長くかかったことにする
  const out = h.deps.out;
  h.deps.out = (line) => {
    out(line);
    if (line === "@A") h.time.current += slowMs;
  };
  assert.equal(await inspect(h.deps), 0);
  assert.deepEqual(sleepsBeforeFirstFetch(trace), []);
  assert.deepEqual(gapsBetweenAccounts(trace, ABC), [
    { account: "B", sleeps: [], elapsed: slowMs },
    { account: "C", sleeps: [FETCH_INTERVAL_MS], elapsed: FETCH_INTERVAL_MS },
  ]);
  assert.deepEqual(sleepsAfterLastFetch(trace), []);
});

for (const kind of FETCH_FAILURE_KINDS) {
  const stops = STOPPING_KINDS.includes(kind);
  const expectation = stops ? "やり直さず、3 件目を取得せず、止めたことと 3 件目の名前を示す 1 行を出して" : "前の取得の終わりから待って 3 件目を取得して";
  test(`V9（試し取得の止め）: 2 件目の取得の失敗が ${kind} なら、${expectation}終了コード 1`, async () => {
    const h = harness({ accounts: ABC, fetch: { B: fetchFailed(kind) } });
    const trace = traceFetchesAndSleeps(h, FETCH_MS);
    assert.equal(await inspect(h.deps), 1);
    const head = [...okLines("A"), ...failedLines("B", kind)];
    if (!stops) {
      assert.deepEqual(h.fetcher.calls, ABC);
      // 3 件目の取得の始まりは、2 件目の（失敗した）取得の終わりから待ちの長さの後
      assert.deepEqual(gapsBetweenAccounts(trace, ABC), PACED_ABC);
      assert.deepEqual(sleepsAfterLastFetch(trace), []);
      assert.deepEqual(h.lines, [...head, ...okLines("C")]);
      return;
    }
    // 2 件目の取得の口は 1 回だけ（一時的な失敗でもやり直さない）。止めた後は待たない
    assert.deepEqual(h.fetcher.calls, ["A", "B"]);
    assert.deepEqual(sleepsAfterLastFetch(trace), []);
    // 止めの 1 行の期待する文は、文面の関数を使わずに書く（文面の取り違えを試験が見逃さないよう）
    assert.deepEqual(h.lines, [...head, "取得の失敗のため、X への要求を続けずに止めました（取得しなかったアカウント: @C）"]);
  });
}

test("V9（試し取得の止め）: 止めたときの 1 行には、取得しなかったアカウントの名前を設定の順にすべて並べる", async () => {
  // 設定の順（D、C）を名前の順と違えて、出力の側で名前を並べ替える誤りも見分ける
  const h = harness({ accounts: ["A", "B", "D", "C"], fetch: { B: fetchFailed("rate-limited") } });
  assert.equal(await inspect(h.deps), 1);
  assert.deepEqual(h.fetcher.calls, ["A", "B"]);
  assert.deepEqual(h.lines, [
    ...okLines("A"),
    ...failedLines("B", "rate-limited"),
    "取得の失敗のため、X への要求を続けずに止めました（取得しなかったアカウント: @D、@C）",
  ]);
});

for (const kind of STOPPING_KINDS) {
  test(`V9（試し取得の止め）: 3 件目（最後）の取得の失敗が ${kind} なら、取得しなかったアカウントが無いので、止めた 1 行を出さずに終了コード 1`, async () => {
    const h = harness({ accounts: ABC, fetch: { C: fetchFailed(kind) } });
    const trace = traceFetchesAndSleeps(h, FETCH_MS);
    assert.equal(await inspect(h.deps), 1);
    assert.deepEqual(h.fetcher.calls, ABC);
    assert.deepEqual(h.lines, [...okLines("A"), ...okLines("B"), ...failedLines("C", kind)]);
    // 最後の取得の後には待たない
    assert.deepEqual(sleepsAfterLastFetch(trace), []);
  });
}

test("V9（取得の間の待ち）: 試し取得で、取得の間の待ちの間に終了要求の印が立つと、次のアカウントを取得せず、終了要求の戻り値で戻る", async () => {
  let flag = false;
  const h = harness({ accounts: ABC });
  h.deps.interrupted = () => flag;
  const sleep = h.deps.sleep;
  h.deps.sleep = async (ms) => {
    await sleep(ms);
    if (ms === FETCH_INTERVAL_MS) flag = true;
  };
  assert.equal(await inspect(h.deps), INTERRUPTED_CODE);
  assert.deepEqual(h.fetcher.calls, ["A"]);
  assert.deepEqual(h.time.sleeps, [FETCH_INTERVAL_MS]);
  assert.deepEqual(h.lines, okLines("A"));
  assert.equal(h.lock.released, 1);
});
