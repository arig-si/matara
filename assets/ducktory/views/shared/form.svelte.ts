import { onDestroy } from 'svelte'

export interface FormProps {
  values: Record<string, string>
  errors: Record<string, string[]>
}

interface Callbacks {
  onChange?: (values: Record<string, string>) => void
  onSubmit: (values: Record<string, string>) => void
}

const changeDelayMs = 300

export function createForm(props: () => FormProps, callbacks: Callbacks) {
  const values = $state({ ...props().values })
  const touched = $state<Record<string, boolean>>({})
  let submitted = $state(false)
  let timer: ReturnType<typeof setTimeout> | undefined

  onDestroy(() => clearTimeout(timer))

  return {
    values,
    set(field: string, value: string) {
      values[field] = value
      touched[field] = true
      clearTimeout(timer)
      timer = setTimeout(() => callbacks.onChange?.({ ...values }), changeDelayMs)
    },
    error(field: string): string | undefined {
      return submitted || touched[field] ? props().errors[field]?.[0] : undefined
    },
    submit(event: SubmitEvent) {
      event.preventDefault()
      clearTimeout(timer)
      submitted = true
      callbacks.onSubmit({ ...values })
    },
  }
}
