export interface CardForm {
  id: string
  title: string
  why: string
}

export type Sent = Promise<{ sent: boolean } | undefined>

interface Draft {
  title: string
  why: string
  fields: Record<string, { label: string; text: string }>
}

export function createCardForms() {
  const drafts = $state<Record<string, Draft>>({})
  const busy = $state<Record<string, boolean>>({})

  return {
    value: (form: CardForm, name: string, current = '') => drafts[form.id]?.fields[name]?.text ?? current,
    write(form: CardForm, name: string, label: string, text: string) {
      drafts[form.id] ??= { title: form.title, why: form.why, fields: {} }
      drafts[form.id].fields[name] = { label, text }
    },
    busy: (form: CardForm) => !!busy[form.id],
    async submit(form: CardForm, send: () => Sent) {
      if (busy[form.id]) return
      busy[form.id] = true
      try {
        const response = await send()
        if (response?.sent) delete drafts[form.id]
      } finally {
        busy[form.id] = false
      }
    },
    discard(id: string) {
      delete drafts[id]
    },
    lost: (onPage: string[]) =>
      Object.entries(drafts)
        .filter(([id]) => !onPage.includes(id) && !busy[id])
        .map(([id, { title, why, fields }]) => ({ id, title, why, fields: Object.values(fields).filter((field) => field.text.trim()) }))
        .filter((notice) => notice.fields.length),
  }
}
