import { Appearance, processColor, renderRoot } from 'nitro-ui-renderer'
import { Application, ViewController, Window } from 'nitro-ui-renderer/hybrids'
import { App } from './App'
import { COLORS } from './constants/theme'

Application.registerRoot((scene) => {
  const controller = new ViewController()
  const unmount = renderRoot(<App />, controller, scene)
  const window = new Window(scene, controller)
  const { background } = COLORS[Appearance.getColorScheme()]
  controller.view.setBackgroundColor(processColor(background))
  window.addOnClosedListener(unmount)
  return window
})
