import {file} from './file'
import styles from './window.module.css'

const sites = [
  {
    name: 'spacejam',
    title: 'Space Jam',
    host: 'spacejam.com',
    path: '/1996/'
  },
  {name: 'nasa', title: 'NASA', host: 'nasa.gov', icon: 'nasa-icon.webp'},
  {
    name: 'threejs',
    title: 'Three.js – JavaScript 3D Library',
    host: 'threejs.org',
    icon: 'threejs-icon.svg'
  },
  {
    name: 'linear',
    title: 'Linear – The system for product development',
    host: 'linear.app',
    icon: 'linear-icon.svg'
  }
]

// as apps/browser/components/Icons.tsx has them
const icons = {
  close: 'M5 5l6 6M11 5l-6 6',
  plus: 'M8 3.5v9M3.5 8h9',
  back: 'M13 8H3.5M7.5 4L3.5 8l4 4',
  forward: 'M3 8h9.5M8.5 4L12.5 8l-4 4',
  reload: 'M12.08 9.9A4.5 4.5 0 1 1 11.18 4.82L13 6.5M13 3v3.5H9.5',
  lock: 'M4.75 7h6.5a1.25 1.25 0 0 1 1.25 1.25v4a1.25 1.25 0 0 1-1.25 1.25h-6.5a1.25 1.25 0 0 1-1.25-1.25v-4a1.25 1.25 0 0 1 1.25-1.25zM5.5 7V5a2.5 2.5 0 0 1 5 0v2',
  save: 'M2.25 8a5.75 5.75 0 1 0 11.5 0a5.75 5.75 0 1 0-11.5 0M8 5.25v5.5M5.25 8h5.5',
  bookmark: 'M4.5 2.5h7v11L8 10.75 4.5 13.5z',
  sliders:
    'M2 5h5.25M10.75 5H14M2 11h2.25M7.75 11H14M7.25 5a1.75 1.75 0 1 0 3.5 0a1.75 1.75 0 1 0-3.5 0M4.25 11a1.75 1.75 0 1 0 3.5 0a1.75 1.75 0 1 0-3.5 0'
}

function Icon(props: {name: keyof typeof icons}) {
  return (
    <svg viewBox="0 0 16 16" fill="none" stroke="currentColor" stroke-width="1.25">
      <path d={icons[props.name]} />
    </svg>
  )
}

// Helder's window, its bar after apps/browser/browser.module.css: radio
// buttons, which tabs.js turns. (checked as an attribute: the property is not
// written)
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
              {site.icon ? <img src={file(site.icon)} alt="" /> : <b>S</b>}
              <span>{site.title}</span>
              <Icon name="close" />
            </label>
          ))}
          <Icon name="plus" />
        </div>
        <div class={styles.bar}>
          <Icon name="back" />
          <Icon name="forward" />
          <Icon name="reload" />
          <div>
            <Icon name="lock" />
            {sites.map(site => (
              <p>
                {site.host}
                <span>{site.path ?? ''}</span>
              </p>
            ))}
            <Icon name="save" />
          </div>
          <Icon name="bookmark" />
          <Icon name="sliders" />
        </div>
        <div class={styles.pages}>
          {sites.map(site => (
            <img
              src={file(site.name + '.webp')}
              alt={'Helder showing ' + site.host}
            />
          ))}
        </div>
      </div>
    </div>
  )
}
