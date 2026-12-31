import type { Json } from '../channels/client.ts';

type User = { id: number; name: string; tabs: number; cursors: number[] };
const ascending = (a: number, b: number) => a - b;

// The displayed roster is a live view. A cursor frame changes only its owner's
// positions, even if two tabs belonging to that user started at the same spot.
export class Room {
  private version?: number;
  private tabs = new Map<string, { user: User; position: number }>();
  private members = new Map<number, User>();
  private state = { tabs: 0, users: [] as User[] };

  apply(frame: Json) {
    const { v, full, base, add, del, move } = frame;
    if (!Number.isSafeInteger(v) || v < 0 || (this.version !== undefined && v < this.version)) {
      throw Error('invalid room version, rejoin required');
    }
    if (full !== undefined) {
      this.tabs.clear();
      this.members.clear();
    } else if (this.version === undefined || this.version !== base) {
      throw Error('room update gap, rejoin required');
    }

    for (const key of del ?? []) {
      const tab = this.tabs.get(key);
      if (!tab) throw Error('unknown tab, rejoin required');
      const { user, position } = tab;
      user.cursors.splice(user.cursors.indexOf(position), 1);
      if (--user.tabs === 0) this.members.delete(user.id);
      this.tabs.delete(key);
    }
    for (const [key, id, name, position] of full ?? add ?? []) {
      if (this.tabs.has(key)) throw Error('duplicate tab, rejoin required');
      let user = this.members.get(id);
      if (!user) {
        user = { id, name, tabs: 0, cursors: [] };
        this.members.set(id, user);
      }
      this.tabs.set(key, { user, position });
      user.tabs++;
      user.cursors.push(position);
      if (user.tabs > 1) user.cursors.sort(ascending);
    }
    for (const [key, position] of move ?? []) {
      const tab = this.tabs.get(key);
      if (!tab) throw Error('unknown cursor, rejoin required');
      const positions = tab.user.cursors;
      positions[positions.indexOf(tab.position)] = position;
      tab.position = position;
      if (positions.length > 1) positions.sort(ascending);
    }
    if (full || add?.length || del?.length) {
      this.state.users = [...this.members.values()].sort((a, b) => a.id - b.id);
      this.state.tabs = this.tabs.size;
    }
    this.version = v;
    return this.state;
  }
}
