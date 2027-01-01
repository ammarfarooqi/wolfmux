import {
  Box3, DirectionalLight, HemisphereLight, OrthographicCamera, Scene, Vector3, WebGLRenderer,
} from '../../vendor/three.module.min.js';
import { roleJob } from '../../scene/activity.js';

export function createFocusPortrait() {
  let renderer;
  let hero;
  let environment;
  let generation = 0;
  const scene = new Scene();
  const key = new DirectionalLight(0xffeed7, 3);
  key.position.set(-4, 7, 5);
  scene.add(key, new HemisphereLight(0xd8f3ff, 0x9a9287, 2));
  const camera = new OrthographicCamera(-2, 2, 2, -2, .1, 30);

  function clear() {
    generation += 1;
    hero?.dispose();
    hero = null;
  }

  return {
    async show({ agent }) {
      clear();
      const selected = generation;
      const cast = await import('./full/index.js');
      if (selected !== generation) return null;
      if (!renderer) {
        renderer = new WebGLRenderer({ alpha: true, antialias: true });
        renderer.setSize(520, 520, false);
        renderer.domElement.setAttribute('aria-hidden', 'true');
        environment = cast.environment(renderer);
        scene.environment = environment.texture;
      }
      hero = cast.build(roleJob(agent) ?? 'crew', agent.id, 'agent');
      if (!hero) return null;
      hero.setReducedMotion(true);
      scene.add(hero.object);
      const bounds = new Box3().setFromObject(hero.object, true);
      const center = bounds.getCenter(new Vector3());
      const size = bounds.getSize(new Vector3()).length() * .57;
      camera.left = camera.bottom = -size;
      camera.right = camera.top = size;
      camera.position.copy(center).add(new Vector3(3, 1.5, 8));
      camera.lookAt(center);
      camera.updateProjectionMatrix();
      renderer.render(scene, camera);
      return renderer.domElement;
    },
    dispose() {
      clear();
      scene.environment = null;
      environment?.dispose();
      environment = null;
      renderer?.dispose();
      renderer?.forceContextLoss();
      renderer = null;
    },
  };
}
