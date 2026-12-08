import {Static} from './engine/Static.hx'

export function file(name: string): string {
  return name + '?' + Static.hash('apps/site/public/' + name)
}
