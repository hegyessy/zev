export type Outcome =
  | { ok: true; [key: string]: unknown }
  | { ok: false; error: string }
  | { ok: null };
export interface Membership {
  send(command: { op: string; [key: string]: unknown }): Promise<Outcome>;
  leave(): void;
}
export interface Connection {
  join<State = Record<string, unknown>>(
    topic: string,
    params: Record<string, unknown>,
    callbacks: {
      onState(state: State, signal: AbortSignal): void | Promise<void>;
      onStatus?(status: 'ready' | 'retrying' | 'closed', reason?: string | number): void;
    },
  ): Membership;
  close(): void;
}
export function connect(url: string | URL, options?: {
  token?: () => string | Promise<string>;
  check?: (code: number) => boolean | Promise<boolean>;
  retries?: number;
  onStatus?: (status: 'open' | 'retrying' | 'closed', code?: number) => void;
}): Connection;
