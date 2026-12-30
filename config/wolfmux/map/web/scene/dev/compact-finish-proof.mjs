import assert from 'node:assert/strict';

export async function verifyCompactFinish(page) {
  const result = await page.evaluate(async () => {
    const { T } = await import('/assets/themes/coast/full/forge.js');
    const { compactFinish, palette, studio } = await import('/assets/themes/coast/full/finish.js');
    const size = 256;
    const renderer = new T.WebGLRenderer({ alpha: true });
    const target = new T.WebGLRenderTarget(size, size);
    target.texture.colorSpace = T.SRGBColorSpace;
    const environment = studio(renderer);
    const scene = new T.Scene();
    scene.environment = environment.texture;
    scene.environmentIntensity = .52;
    const camera = new T.OrthographicCamera(-1.15, 1.15, 1.15, -1.15, .1, 20);
    camera.position.set(2.7, 2.4, 4.1);
    camera.lookAt(0, 0, 0);
    const sun = new T.DirectionalLight(0xffead2, 2.25);
    sun.position.set(2, 3, 1);
    scene.add(sun, new T.HemisphereLight(0xe3efff, 0xffcccb, 1.5));
    renderer.setClearColor(0, 0);

    const paints = palette();
    const source = [paints.blue, paints.teal, paints.wood, paints.linen, paints.silver, paints.red];
    const box = new T.BoxGeometry(1.35, 1.35, 1.35);
    const compact = new T.Mesh(box.clone(), source);
    compactFinish(compact);
    const without = (field) => source.map((mat) => {
      const clone = mat.clone();
      clone[field] = null;
      return clone;
    });
    const flatTone = without('map');
    const flatNormal = without('normalMap');
    const render = (mesh) => {
      const pixels = new Uint8Array(size * size * 4);
      scene.add(mesh);
      renderer.setRenderTarget(target);
      renderer.render(scene, camera);
      renderer.readRenderTargetPixels(target, 0, 0, size, size, pixels);
      mesh.removeFromParent();
      return pixels;
    };
    const difference = (reference, candidate) => {
      let samples = 0;
      let delta = 0;
      for (let pixel = 0; pixel < reference.length; pixel += 4) {
        if (!reference[pixel + 3]) continue;
        for (let channel = 0; channel < 3; channel++) {
          delta += Math.abs(reference[pixel + channel] - candidate[pixel + channel]);
          samples++;
        }
      }
      return delta / samples;
    };
    try {
      const reference = render(new T.Mesh(box, source));
      return {
        compact: difference(reference, render(compact)),
        withoutTone: difference(reference, render(new T.Mesh(box, flatTone))),
        withoutNormals: difference(reference, render(new T.Mesh(box, flatNormal))),
      };
    } finally {
      renderer.setRenderTarget(null);
      const library = Object.values(paints).flat();
      for (const texture of new Set(library.flatMap(({ map, normalMap }) => [map, normalMap]))) texture?.dispose();
      for (const mat of [...library, ...flatTone, ...flatNormal, ...compact.material]) mat.dispose();
      box.dispose();
      compact.geometry.dispose();
      environment.dispose();
      target.dispose();
      renderer.dispose();
    }
  });
  console.log('Compact finish mean RGB byte error', result);
  assert.ok(result.withoutTone > 3, 'the fixture must visibly change without the tone maps');
  assert.ok(result.withoutNormals > .12, 'the fixture must visibly change without the normal maps');
  assert.ok(result.compact < .5, 'the one-draw compact material matches visible Full tone and relief');
  assert.ok(result.compact < result.withoutNormals / 3);
}
