// やり直しと投稿の間隔（計画の D8）、アカウントの取得の間の待ちと、試し取得を止める失敗の種類（ADR 0006）、
// 終了要求で止めたときに実行の流れが返す値（INTERRUPTED_CODE。通常の実行と試し取得が読む）。
// X への要求の間隔と止めを、このモジュールにまとめる。待ちと時刻は口を通す。
import type { FetchFailureKind } from "../domain/message.ts";
import type { Clock, FetchResult, Interrupted, PostPort, PostResult, Sleep } from "./ports.ts";

/** 一時的な失敗のあとの待ち（1 回目・2 回目のやり直しの前）。 */
export const RETRY_DELAYS_MS = [5000, 15000] as const;
/** 投稿の口の呼び出しの間に空ける長さ。 */
export const POST_INTERVAL_MS = 1100;
/** これより長い Retry-After は待たずに失敗にする。 */
export const MAX_RETRY_AFTER_SECONDS = 60;
/** アカウントの取得の間に空ける長さ（前のアカウントの取得の終わりから数える。利用者が決めた長さ。ADR 0006）。 */
export const FETCH_INTERVAL_MS = 10_000;

/**
 * 終了要求で止めたときに、実行の流れ（通常の実行と試し取得）が返す値。入口が終了コード 130 か 143 で上書きするので
 * 意味を持たない（D14）。
 */
export const INTERRUPTED_CODE = 0;

/**
 * 試し取得（--dry-run）を、残りのアカウントを取得せずに止める失敗の種類か（ADR 0006）。
 * 対象のアカウントの失敗（見つからない・凍結・非公開）はそのアカウントだけの事情なので止めず、ほかの種類はすべて、
 * X への要求を続けないために止める。
 */
export function stopsDryRun(kind: FetchFailureKind): boolean {
  return kind !== "target-unavailable";
}

/**
 * X の取得を、一時的な失敗のときだけ 2 回までやり直す。
 * 待ちの後に終了要求の印が立っていれば、次の試行に入らず、その前の失敗を返す（D14）。
 */
export async function fetchWithRetry(attempt: () => Promise<FetchResult>, sleep: Sleep, interrupted: Interrupted): Promise<FetchResult> {
  let result = await attempt();
  for (const delay of RETRY_DELAYS_MS) {
    if (result.ok || !result.retryable) return result;
    await sleep(delay);
    if (interrupted()) return result;
    result = await attempt();
  }
  return result;
}

/**
 * 間隔（interval）に足りない残りの待ち（ミリ秒）。0 以下なら待たない。経過は単調な時計の差で小数になりうるが、Node.js の
 * タイマーは小数の遅れを整数に切り捨てる（公式文書の setTimeout の節）ので、切り上げて、間隔が足りなくならないようにする。
 */
function remainingWait(interval: number, elapsed: number): number {
  return Math.ceil(interval - elapsed);
}

/** 終了要求の印が立っていたため、投稿の口を呼ばなかったときの結果。 */
const NOT_ATTEMPTED: PostResult = { ok: false, retryable: false };

/**
 * 投稿の口を包み、呼び出しの間隔を守り、一時的な失敗と 429 をやり直す。
 * 待ちの後と各試行の前に終了要求の印を見て、立っていれば投稿の口を呼ばずに失敗として戻る（D14）。
 */
export class PacedPoster {
  private lastCall: number | undefined;
  private readonly inner: PostPort;
  private readonly sleep: Sleep;
  private readonly now: Clock;
  private readonly interrupted: Interrupted;

  constructor(inner: PostPort, sleep: Sleep, now: Clock, interrupted: Interrupted) {
    this.inner = inner;
    this.sleep = sleep;
    this.now = now;
    this.interrupted = interrupted;
  }

  get textLimit(): number {
    return this.inner.textLimit;
  }

  measure(text: string): number {
    return this.inner.measure(text);
  }

  private async callOnce(text: string): Promise<PostResult> {
    if (this.lastCall !== undefined) {
      const wait = remainingWait(POST_INTERVAL_MS, this.now() - this.lastCall);
      if (wait > 0) await this.sleep(wait);
    }
    if (this.interrupted()) return NOT_ATTEMPTED;
    try {
      return await this.inner.post(text);
    } finally {
      this.lastCall = this.now();
    }
  }

  async post(text: string): Promise<PostResult> {
    let result = await this.callOnce(text);
    for (const delay of RETRY_DELAYS_MS) {
      if (result.ok || !result.retryable) return result;
      if (result.retryAfterSeconds !== undefined) {
        if (result.retryAfterSeconds > MAX_RETRY_AFTER_SECONDS) return result;
        await this.sleep(result.retryAfterSeconds * 1000);
      } else {
        await this.sleep(delay);
      }
      if (this.interrupted()) return result;
      result = await this.callOnce(text);
    }
    return result;
  }
}

/** 終了要求の印が立っていたため、取得を呼ばなかったときの結果。 */
export const FETCH_INTERRUPTED = "interrupted";

/**
 * アカウントの取得を包み、取得の間を空ける（通常の実行と試し取得が同じ部品を通る。ADR 0006。PacedPoster と同じ作り）。
 * 1 件目は待たず、2 件目からは、前の取得の終わりから FETCH_INTERVAL_MS に足りない分だけ待つ。前の取得の後の訳と投稿の
 * 時間は、待ちから差し引かれる。待ちの後（待たないときは呼ぶ前）に終了要求の印を見て、立っていれば取得を呼ばずに
 * FETCH_INTERRUPTED を返す。
 */
export class PacedFetcher {
  private lastEnd: number | undefined;
  private readonly sleep: Sleep;
  private readonly now: Clock;
  private readonly interrupted: Interrupted;

  constructor(sleep: Sleep, now: Clock, interrupted: Interrupted) {
    this.sleep = sleep;
    this.now = now;
    this.interrupted = interrupted;
  }

  /**
   * 1 件のアカウントの取得（fetchAccount）を、取得の間を空けて呼ぶ。通常の実行では、やり直しを含む取得の全体（fetchWithRetry）を
   * 渡す（1 回ごとの試みを包むと、やり直しの前の待ちが延びるため）。前の取得の終わりは、渡した取得が終わった時刻（やり直した
   * ときは最後の試みの終わり）である。
   */
  async fetch(fetchAccount: () => Promise<FetchResult>): Promise<FetchResult | typeof FETCH_INTERRUPTED> {
    if (this.lastEnd !== undefined) {
      const wait = remainingWait(FETCH_INTERVAL_MS, this.now() - this.lastEnd);
      if (wait > 0) await this.sleep(wait);
    }
    if (this.interrupted()) return FETCH_INTERRUPTED;
    try {
      return await fetchAccount();
    } finally {
      this.lastEnd = this.now();
    }
  }
}
