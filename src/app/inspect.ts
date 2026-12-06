// 試し取得（--dry-run。計画の手順 6・V1）。取得だけを行い、投稿も記録の読み書きもしない。
// --show-text のときだけ、各ポストの行の次に本文の行を出す（D17）。
// アカウントの取得の間は通常の実行と同じ部品で待ち、X への要求を続けない種類の取得の失敗で止める（ADR 0006）。
import { CONFIG_UNREADABLE, dryRunStoppedLine, fetchFailureLine, formatJst, showTextLine } from "../domain/message.ts";
import { classifyAll, postedAtOf } from "../domain/post.ts";
import type { PostKind } from "../domain/post.ts";
import { rankCounted } from "../domain/select.ts";
import type { StopReason } from "../domain/select.ts";
import type { Clock, ConfigPort, FetchPort, Interrupted, LockPort, Output, SecretBundle, SecretsPort, Sleep } from "./ports.ts";
import { FETCH_INTERRUPTED, INTERRUPTED_CODE, PacedFetcher, stopsDryRun } from "./retry.ts";
import { withSession } from "./session.ts";

export type InspectDeps = {
  secrets: SecretsPort;
  lock: LockPort;
  config: ConfigPort;
  makeFetcher(bundle: SecretBundle): FetchPort;
  out: Output;
  /** 各ポストの本文の行も出すか（--show-text。D17）。既定は出さない。 */
  showText?: boolean;
  /** アカウントの取得の間の待ちと時刻（ADR 0006）。 */
  sleep: Sleep;
  now: Clock;
  /** 終了要求を受けた印（D14）。立っていない間は false。 */
  interrupted: Interrupted;
};

const KIND_TEXT: Record<PostKind, string> = {
  own: "通常",
  quote: "引用",
  reply: "返信",
  retweet: "リポスト",
  foreign: "他人のポスト",
};

const STOP_TEXT: Record<StopReason, string> = {
  exhausted: "取得: 並びの終わりまで取得した",
  enough: "取得: 通常のポストが 20 件そろったので途中でやめた",
  limit: "取得: 要求の回数か件数の上限で途中でやめた",
};

/**
 * 試し取得。終了コードを返す（取得の失敗か設定の失敗があれば 1、ほかは 0）。取得はやり直さない。
 * X への要求を続けない種類の取得の失敗（stopsDryRun）を受けたら、残りのアカウントを取得せずに、取得しなかったアカウントの
 * 名前の 1 行を出して止める（最後のアカウントなら、取得しなかったアカウントが無いので、その 1 行は出さない）。
 * 終了要求の印が立ったら、次のアカウントを取得せずに戻る。
 */
export function inspect(deps: InspectDeps): Promise<number> {
  return withSession(deps, async (bundle) => {
    const config = await deps.config.read();
    if (!config.ok) {
      deps.out(CONFIG_UNREADABLE);
      return 1;
    }
    const fetcher = deps.makeFetcher(bundle);
    const pacedFetcher = new PacedFetcher(deps.sleep, deps.now, deps.interrupted);
    let code = 0;
    for (const [index, account] of config.accounts.entries()) {
      if (deps.interrupted()) return INTERRUPTED_CODE;
      const result = await pacedFetcher.fetch(() => fetcher.fetchAccount(account));
      if (result === FETCH_INTERRUPTED) return INTERRUPTED_CODE;
      if (!result.ok) {
        deps.out(fetchFailureLine([{ account, kind: result.kind }]));
        deps.out(`X への要求の回数: ${result.requests}`);
        code = 1;
        if (stopsDryRun(result.kind)) {
          const notFetched = config.accounts.slice(index + 1);
          if (notFetched.length > 0) deps.out(dryRunStoppedLine(notFetched));
          return 1;
        }
        continue;
      }
      const classified = classifyAll(result.posts, result.targetUserId);
      const ranks = rankCounted(classified);
      deps.out(`@${account}`);
      for (const c of classified) {
        const rank = ranks.get(c.facts.id);
        deps.out(
          [
            c.facts.id,
            `${formatJst(postedAtOf(c.facts))}（日本時間）`,
            `種類=${KIND_TEXT[c.kind]}`,
            `固定表示=${c.facts.isPinned ? "はい" : "いいえ"}`,
            `順位=${rank === undefined ? "-" : String(rank)}`,
          ].join(" "),
        );
        if (deps.showText === true) deps.out(showTextLine(c.facts.text));
      }
      deps.out(STOP_TEXT[result.stop]);
      deps.out(`X への要求の回数: ${result.requests}`);
    }
    return code;
  });
}
