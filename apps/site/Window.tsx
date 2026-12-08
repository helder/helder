import {file} from './file'
import styles from './window.module.css'

const sites = [
  {name: 'spacejam', title: 'Space Jam', url: 'spacejam.com/1996'},
  {name: 'nasa', title: 'NASA', url: 'nasa.gov'},
  {name: 'threejs', title: 'Three.js', url: 'threejs.org'},
  {name: 'linear', title: 'Linear', url: 'linear.app'}
]

// Helder's window as it drew itself with these tabs (helder run apps/browser
// --headless --size 1280x800 --scale 2 --snap): radio buttons, which tabs.js
// turns. macOS draws the three lights. (checked as an attribute: the property
// is not written)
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
        <div class={styles.bar}>
          {sites.map(site => (
            <img src={file(site.name + '-bar.webp')} alt="" />
          ))}
          <i />
          <i />
          <i />
          {sites.map(site => (
            <label for={site.name} />
          ))}
        </div>
        <div class={styles.pages}>
          {sites.map(site => (
            <img
              src={file(site.name + '.webp')}
              alt={'Helder showing ' + site.url}
            />
          ))}
        </div>
      </div>
    </div>
  )
}
