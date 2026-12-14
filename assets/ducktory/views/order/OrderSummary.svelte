<script lang="ts" module>
  import type { Moment } from '../../design-system'

  export interface OrderSummaryProps {
    title: string
    floor: { name: string; href: string }
    submission: string
    submitted: Moment
    step: { current: string; next: string | null; number: number | null; total: number | null }
    state: { label: string; duration: string | null; ended: Moment | null; note: string | null }
    spent: string
    budget: string
    percentSpent: number
    overBudget: boolean
    items: { done: number; total: number; now: string | null }
    actionable: boolean
    href: string
    ordersHref: string
  }
</script>

<script lang="ts">
  import {
    Breadcrumb,
    Button,
    Card,
    CardDescription,
    Fact,
    Facts,
    Field,
    FieldDescription,
    FieldError,
    FieldLabel,
    FormDialog,
    Gantt,
    Input,
    Link,
    Page,
    PageHeader,
    Progress,
    StepLine,
    Textarea,
    Timestamp,
  } from '../../design-system'
  import { navigate } from '../shared/links'
  import NeedsYou, { type NeedsYouProps } from './NeedsYou.svelte'
  import Outcome, { type OutcomeProps } from './Outcome.svelte'
  import Request, { type RequestProps } from './Request.svelte'
  import { timelineChart, type OrderTimelineProps } from './timeline'
  import WorkItemDrawer, { type WorkItemProps } from './WorkItemDrawer.svelte'

  interface Props {
    order: OrderSummaryProps
    timeline: OrderTimelineProps | null
    needsYou: NeedsYouProps | null
    outcome: OutcomeProps
    request: RequestProps
    item: WorkItemProps | null
    dialog: 'cancel' | 'budget' | null
    error: string | null
    onOpenDialog: (dialog: 'cancel' | 'budget') => void
    onCloseDialog: () => void
    onClearError: () => void
    onCancelOrder: (reason: string) => Promise<unknown>
    onChangeBudget: (budget: string) => Promise<unknown>
    onCloseItem: () => void
    onAnswerAsk: (id: string, answer: string) => Promise<{ sent: boolean } | undefined>
    onClearAskError: (id: string) => void
    onAcceptDelivery: () => Promise<{ sent: boolean } | undefined>
    onRejectDelivery: (reason: string) => Promise<{ sent: boolean } | undefined>
    onClearRejectError: () => void
    onAmendRequest: (amendment: { reply: string; title: string; request: string }) => Promise<{ sent: boolean } | undefined>
    onClearAmendError: () => void
  }

  let { order, timeline, needsYou, outcome, request, item, dialog, error, onOpenDialog, onCloseDialog, onClearError, onCancelOrder, onChangeBudget, onCloseItem, onAnswerAsk, onClearAskError, onAcceptDelivery, onRejectDelivery, onClearRejectError, onAmendRequest, onClearAmendError }: Props = $props()

  const chart = $derived(timeline ? timelineChart(timeline, order.href, item?.id ?? null) : null)

  let reason = $state('')
  let budget = $state('')

  function open(next: 'cancel' | 'budget') {
    reason = ''
    budget = ''
    onOpenDialog(next)
  }

  const clear = () => {
    if (error) onClearError()
  }
</script>

<Page>
  {#snippet header()}
    <PageHeader title={order.title}>
      {#snippet above()}
        <Breadcrumb items={[{ label: 'Work Orders', link: navigate(order.ordersHref) }, { label: order.title }]} />
      {/snippet}
      {#snippet actions()}
        {#if order.actionable}
          <Button variant="outline" size="sm" onclick={() => open('cancel')}>Cancel Work Order</Button>
          <Button variant="outline" size="sm" onclick={() => open('budget')}>Change budget</Button>
        {/if}
      {/snippet}
    </PageHeader>
  {/snippet}

  <Card>
    <CardDescription>
      <Link {...navigate(order.floor.href)}>{order.floor.name}</Link>
      · {order.submission}, <Timestamp {...order.submitted} />
    </CardDescription>
    <StepLine label="Progress of this Work Order" {...order.step} next={order.step.next ?? undefined} number={order.step.number ?? undefined} total={order.step.total ?? undefined} />
    <Facts>
      {#snippet endedAt()}
        {#if order.state.ended}<Timestamp {...order.state.ended} />{/if}
      {/snippet}
      <Fact label={order.state.label} value={order.state.duration ?? endedAt} note={order.state.note ?? undefined} />
      <Fact label="Spent" value="{order.spent} of {order.budget}" note={order.overBudget ? 'Over budget' : undefined} flagged={order.overBudget} class="min-w-44">
        <Progress label="Budget spent" value={order.percentSpent} valueText="{order.spent} of {order.budget}" tone={order.overBudget ? 'warning' : 'brand'} />
      </Fact>
      <Fact label="Work Items" value="{order.items.done} of {order.items.total} done" note={order.items.now ? `Now: ${order.items.now}` : undefined} />
    </Facts>
  </Card>

  <NeedsYou
    needs={needsYou}
    onRaiseBudget={() => open('budget')}
    onCancelOrder={() => open('cancel')}
    {onAnswerAsk}
    {onClearAskError}
    {onAcceptDelivery}
    {onRejectDelivery}
    {onClearRejectError}
    {onAmendRequest}
    {onClearAmendError}
  />

  <Outcome {outcome} />

  <Request {request} />

  {#if chart}
    <Card title="Timeline" class="min-w-0 gap-medium p-3 sm:p-6">
      <Gantt
        label="Timeline of this Work Order"
        {...chart}
        segmentLabels={{ 'on-hold': 'Blocked' }}
        slotMinutes={5}
        slotWidth={100}
        laneIcons={false}
        cornerLabel="UTC"
      />
    </Card>
  {/if}
</Page>

<WorkItemDrawer {item} onClose={onCloseItem} />

<FormDialog
  open={dialog === 'cancel'}
  title="Cancel this Work Order?"
  {error}
  submitLabel="Cancel the Work Order"
  submitVariant="destructive"
  cancelLabel="Keep it"
  onSubmit={() => onCancelOrder(reason)}
  onClose={onCloseDialog}
>
  {#snippet description()}Work stops and the Work Order ends as cancelled. This cannot be undone.{/snippet}
  <Field>
    <FieldLabel>Reason (optional)</FieldLabel>
    <Textarea bind:value={reason} oninput={clear} />
  </Field>
</FormDialog>

<FormDialog
  open={dialog === 'budget'}
  title="Change the budget"
  submitLabel="Change budget"
  cancelLabel="Keep it"
  onSubmit={() => onChangeBudget(budget)}
  onClose={onCloseDialog}
>
  <Field invalid={error ? true : undefined}>
    <FieldLabel>New budget</FieldLabel>
    <Input bind:value={budget} inputmode="decimal" aria-invalid={error ? 'true' : undefined} oninput={clear} />
    <FieldDescription>{order.spent} spent of a {order.budget} budget.</FieldDescription>
    <FieldError match={!!error}>{error}</FieldError>
  </Field>
</FormDialog>
