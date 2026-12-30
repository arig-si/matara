import { render } from 'svelte/server'
import Outcome from '../../../assets/ducktory/views/order/Outcome.svelte'

globalThis.renderOutcome = (files, attachments) => render(Outcome, {
  props: {
    outcome: {
      status: 'delivered', attempt: 1, delivered: null, decided: null,
      resultSanitizedHtml: null, cancelReason: null, rejected: [],
      attachments,
      files,
    },
  },
}).body
