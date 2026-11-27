/** A demo is a static site: trace files only, no local-server connection. */
export const DEMO = import.meta.env.MODE === 'demo'
export const sampleTraceUrl = `${import.meta.env.BASE_URL}sample.chassis-trace.json`
