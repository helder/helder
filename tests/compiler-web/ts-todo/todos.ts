// compiler-web's TypeScript program's data (the lane adds a type error here)
export function shown(items: string[]): string {
	return items.length === 0 ? "Nothing here." : items.join(", ");
}
