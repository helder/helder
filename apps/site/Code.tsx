import styles from './code.module.css'

type Kind = 'string' | 'tag' | 'word' | 'call' | 'number' | 'mark'

// a quoted text, a tag's name, a name, a number, what is between them
const tokens = /'[^']*'|<\/?\w+|[A-Za-z_$][\w$]*|\d+|\s+|=>|[^\s\w]/g
const keywords = ['import', 'from', 'const', 'await']

function kind(text: string, before: string, after: string): Kind | null {
  if (text.startsWith("'")) return 'string'
  if (/^<\/?\w/.test(text)) return 'tag'
  if (keywords.includes(text)) return 'word'
  if (/^[A-Za-z_$]/.test(text)) return after.startsWith('(') ? 'call' : null
  // (+1 is a button's text)
  if (/^\d/.test(text)) return before.endsWith('+') ? null : 'number'
  return 'mark'
}

function Token(props: {kind: Kind; text: string}) {
  return <span class={styles[props.kind]}>{props.text}</span>
}

export function Code(props: {text: string}) {
  const {text} = props
  let at = 0
  const parts = (text.match(tokens) ?? []).map(part => {
    const start = at
    at += part.length
    if (part.trim() === '') return part
    const type = kind(part, text.slice(0, start), text.slice(at))
    return type ? <Token kind={type} text={part} /> : part
  })
  return <pre class={styles.code}>{parts}</pre>
}

export function Shell(props: {text: string}) {
  const lines = props.text.split('\n').map(line => {
    const [name, ...rest] = line.split(' ')
    return (
      <div>
        <Token kind="call" text={name} /> {rest.join(' ')}
      </div>
    )
  })
  return <pre class={styles.code}>{lines}</pre>
}
