// monaco-yaml drives its worker through monaco-worker-manager 2.x, which calls
// the pre-0.53 createWebWorker({ moduleId, label, createData }). Monaco 0.57
// only accepts { worker }, and expects the worker to be sent "ignore" and then
// createData (see its internal createWebWorker). This is that handshake, with
// the same createWorkerManager surface monaco-yaml uses. The worker side
// (monaco-worker-manager/worker) is unchanged.
export function createWorkerManager(monaco, { createData, interval = 30000, label, moduleId, stopWhenIdleFor = 120000 }) {
  let worker;
  let lastUsed = 0;
  const stop = () => {
    worker?.dispose();
    worker = undefined;
  };
  const timer = setInterval(() => {
    if (worker && Date.now() - lastUsed > stopWhenIdleFor) stop();
  }, interval);
  return {
    dispose() {
      clearInterval(timer);
      stop();
    },
    getWorker(...resources) {
      lastUsed = Date.now();
      worker ??= monaco.editor.createWebWorker({
        worker: Promise.resolve(window.MonacoEnvironment.getWorker(moduleId, label)).then((w) => {
          w.postMessage('ignore');
          w.postMessage(createData);
          return w;
        }),
      });
      return worker.withSyncedResources(resources);
    },
    updateCreateData(next) {
      createData = next;
      stop();
    },
  };
}
