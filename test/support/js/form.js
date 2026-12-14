import { createForm } from '../../../assets/ducktory/views/shared/form.svelte.ts'

const pause = () => new Promise((resolve) => setTimeout(resolve, 450))

globalThis.run = async (sendsOnChange, steps) => {
  const out = []
  let props = { values: { email: 'duck@pond.example', password: '' }, errors: {} }
  const form = createForm(() => props, {
    onChange: (values) => out.push(['change', values]),
    sendsOnChange: sendsOnChange ?? undefined,
    onSubmit: (values) => out.push(['submit', values]),
    check: (values) => ({ password: values.password.length < 3 ? 'short' : undefined }),
  })
  for (const [step, ...args] of steps) {
    if (step === 'set') {
      form.set(...args)
      await pause()
    }
    if (step === 'props') props = { values: { email: args[0], password: '' }, errors: {} }
    if (step === 'submit') form.submit({ preventDefault: () => {} })
    if (step === 'read') out.push(['value', form.values[args[0]], form.error(args[0]) ?? null])
  }
  return JSON.stringify(out)
}
