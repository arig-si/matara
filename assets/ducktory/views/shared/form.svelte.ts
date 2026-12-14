export interface FormProps {
  values: Record<string, string>
  errors: Record<string, string[]>
}

interface Callbacks {
  onChange?: (values: Record<string, string>) => void
  sendsOnChange?: string[]
  onSubmit: (values: Record<string, string>) => void
  check?: (values: Record<string, string>) => Record<string, string | undefined>
}

const changeDelayMs = 300

export function createForm(props: () => FormProps, callbacks: Callbacks) {
  const values = $state({ ...props().values })
  const touched = $state<Record<string, boolean>>({})
  let submitted = $state(false)
  let sent = $state<Record<string, string>>({})
  let timer: ReturnType<typeof setTimeout> | undefined

  $effect(() => () => clearTimeout(timer))

  const sends = callbacks.sendsOnChange ?? []
  const picked = () => Object.fromEntries(sends.map((field) => [field, values[field]]))

  return {
    values,
    set(field: string, value: string) {
      values[field] = value
      touched[field] = true
      if (!sends.includes(field)) return
      clearTimeout(timer)
      timer = setTimeout(() => callbacks.onChange?.(picked()), changeDelayMs)
    },
    error(field: string): string | undefined {
      if (!submitted && !touched[field]) return undefined
      const found = callbacks.check?.(values)[field]
      if (found) return found
      if (!sends.includes(field) && sent[field] !== values[field]) return undefined
      return props().errors[field]?.[0]
    },
    submit(event: SubmitEvent) {
      event.preventDefault()
      clearTimeout(timer)
      submitted = true
      if (Object.values(callbacks.check?.(values) ?? {}).some(Boolean)) return
      sent = { ...values }
      callbacks.onSubmit({ ...values })
    },
  }
}
