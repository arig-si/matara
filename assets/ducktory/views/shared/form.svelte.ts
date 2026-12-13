export interface FormProps {
  name: string
  values: Record<string, string>
  errors: Record<string, string[]>
}

interface Callbacks {
  onChange?: (values: Record<string, string>) => void
  onSubmit?: (values: Record<string, string>) => void
}

export function createForm(props: () => FormProps, callbacks: Callbacks, delay = 300) {
  const values = $state({ ...props().values })
  const touched = $state<Record<string, boolean>>({})
  let submitted = $state(false)
  let timer: ReturnType<typeof setTimeout> | undefined

  return {
    values,
    set(field: string, value: string) {
      values[field] = value
      touched[field] = true
      clearTimeout(timer)
      timer = setTimeout(() => callbacks.onChange?.({ ...values }), delay)
    },
    error(field: string): string | undefined {
      return submitted || touched[field] ? props().errors[field]?.[0] : undefined
    },
    submit(event: SubmitEvent) {
      event.preventDefault()
      clearTimeout(timer)
      submitted = true
      callbacks.onSubmit?.({ ...values })
    },
  }
}
