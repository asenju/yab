import { env, runInDurableObject } from "cloudflare:test";
import { expect, it, vi } from "vitest";
import type { Account } from "../src/account";
import { connect, newAccount, register } from "./helpers";

it("reads each record once when a 4 MiB batch fills before 500 items", async () => {
  const account = newAccount();
  const writer = await connect(account, await register(account));
  await writer.hello();
  const full = Array.from({ length: 64 }, (_, i) => ({ name: String(i), base: 0, blob: "A".repeat(64 * 1024) }));
  expect((await writer.push("full", full)).accepted).toHaveLength(64);
  await writer.push("extra", [{ name: "extra", base: 0, blob: "YQ==" }]);

  const stub = env.ACCOUNT.get(env.ACCOUNT.idFromName(account));
  const reads = await runInDurableObject(stub, async (instance: Account, state) => {
    const exec = vi.spyOn(state.storage.sql, "exec");
    try {
      await instance.webSocketMessage(state.getWebSockets()[0], JSON.stringify({ t: "hello", cursor: 0, v: 1 }));
      let rows = 0;
      for (const [i, [query]] of exec.mock.calls.entries()) {
        if (query.includes("FROM records")) rows += exec.mock.results[i].value.rowsRead;
      }
      return rows;
    } finally {
      exec.mockRestore();
    }
  });
  const first = await writer.next();
  expect(first).toMatchObject({ t: "changes", cursor: 64, more: true });
  expect(first.items).toHaveLength(64);
  expect(await writer.next()).toEqual({
    t: "changes", items: [{ name: "extra", version: 1, seq: 65, blob: "YQ==" }], cursor: 65, more: false,
  });
  expect(reads).toBe(65);
});

it("sets more only for a 501st item and resumes after the first 500", async () => {
  const account = newAccount();
  const token = await register(account);
  const writer = await connect(account, token);
  await writer.hello();
  const changes = Array.from({ length: 500 }, (_, i) => ({ name: String(i), base: 0, blob: "YQ==" }));
  expect((await writer.push("full", changes)).accepted).toHaveLength(500);
  expect(await writer.hello()).toMatchObject({ cursor: 500, more: false });
  await writer.push("extra", [{ name: "extra", base: 0, blob: "Yg==" }]);

  const reader = await connect(account, token);
  const first = await reader.hello();
  expect(first).toMatchObject({ cursor: 500, more: true });
  expect(first.items.map((item: { name: string }) => item.name)).toEqual(changes.map((change) => change.name));
  reader.ws.close();

  const resumed = await connect(account, token);
  expect(await resumed.hello(first.cursor)).toEqual({
    t: "changes", items: [{ name: "extra", version: 1, seq: 501, blob: "Yg==" }], cursor: 501, more: false,
  });
  expect(await resumed.hello(502)).toEqual({ t: "changes", items: [], cursor: 501, more: false });
});
