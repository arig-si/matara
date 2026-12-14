import { createCardForms } from '../../../assets/ducktory/views/order/cardForms.svelte.ts'

const card = { id: 'f1', title: 'Not sent', why: 'It closed' }

globalThis.run = async (steps) => {
  const forms = createCardForms()
  const out = []
  let release
  let form = card
  for (const [step, ...args] of steps) {
    if (step === 'card') form = { ...card, id: args[0] }
    if (step === 'write') forms.write(form, ...args)
    if (step === 'value') out.push(forms.value(form, ...args))
    if (step === 'lost') out.push(forms.lost(args[0]))
    if (step === 'busy') out.push(forms.busy(form))
    if (step === 'discard') forms.discard(form.id)
    if (step === 'submit') await forms.submit(form, async () => ({ sent: args[0] }))
    if (step === 'hold') release = forms.submit(form, () => new Promise((resolve) => (globalThis.resolve = resolve)))
    if (step === 'again') await forms.submit(form, async () => (out.push('sent twice'), { sent: true }))
    if (step === 'release') {
      globalThis.resolve({ sent: args[0] })
      await release
    }
  }
  return JSON.stringify(out)
}
