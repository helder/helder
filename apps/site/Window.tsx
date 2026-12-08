import styles from './window.module.css'

const sites = [
  {name: 'nasa', title: 'NASA', url: 'www.nasa.gov'},
  {name: 'threejs', title: 'Three.js – JavaScript 3D Library', url: 'threejs.org'},
  {name: 'linear', title: 'Linear – The system for product development', url: 'linear.app'}
]

// Helder's window, its tabs radio buttons (tabs.js turns them): the pages as
// Helder drew them (tests/bench/sites.mjs --shots), the window's own parts
// after apps/browser's. (checked as an attribute: the property is not written)
export function Window() {
  return (
    <div class={styles.frame}>
      <div class={styles.window}>
        {sites.map((site, i) => (
          <input
            type="radio"
            name="tab"
            id={site.name}
            ref={(el: Element) => {
              if (i === 0) el.setAttribute('checked', '')
            }}
            aria-label={site.title}
          />
        ))}
        <div class={styles.tabs}>
          <i />
          <i />
          <i />
          {sites.map(site => (
            <label for={site.name}>
              <img src={site.name + '.png'} alt="" />
              <span>{site.title}</span>
            </label>
          ))}
        </div>
        <div class={styles.bar}>
          {sites.map(site => (
            <span>{site.url}</span>
          ))}
        </div>
        <div class={styles.pages}>
          {sites.map(site => (
            <img
              src={site.name + '.webp'}
              alt={'Helder showing ' + site.url}
              width="2560"
              height="1428"
            />
          ))}
        </div>
      </div>
    </div>
  )
}
