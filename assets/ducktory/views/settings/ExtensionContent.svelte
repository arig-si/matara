<script lang="ts" module>
  export type Element =
    | { tag: 'stack'; props: Record<string, never>; children: Element[] }
    | { tag: 'text'; props: { tone?: 'default' | 'muted' }; children: string[] }
    | { tag: 'badge'; props: { tone?: 'neutral' | 'success' | 'warning' | 'danger' }; children: string[] }
    | { tag: 'facts'; props: Record<string, never>; children: Fact[] }
    | { tag: 'button-link'; props: { href: string }; children: string[] }

  interface Fact {
    tag: 'fact'
    props: { label: string }
    children: string[]
  }
</script>

<script lang="ts">
  import { Badge, BlockStack, ButtonLink, Fact as FactView, Facts, SecondaryText } from '../../design-system'

  let { content }: { content: Element } = $props()

  const badges = { neutral: 'neutral', success: 'success', warning: 'warning', danger: 'destructive' } as const
</script>

{#snippet draw(element: Element)}
  {#if element.tag === 'stack'}
    <BlockStack align="start">
      {#each element.children as child, index (index)}{@render draw(child)}{/each}
    </BlockStack>
  {:else if element.tag === 'text'}
    {#if element.props.tone === 'muted'}
      <SecondaryText>{element.children.join('')}</SecondaryText>
    {:else}
      <p>{element.children.join('')}</p>
    {/if}
  {:else if element.tag === 'badge'}
    <Badge variant={badges[element.props.tone ?? 'neutral']}>{element.children.join('')}</Badge>
  {:else if element.tag === 'facts'}
    <Facts>
      {#each element.children as fact, index (index)}
        <FactView label={fact.props.label} value={fact.children.join('')} />
      {/each}
    </Facts>
  {:else if element.tag === 'button-link'}
    <ButtonLink href={element.props.href} variant="outline" size="sm">{element.children.join('')}</ButtonLink>
  {/if}
{/snippet}

<BlockStack align="start">{@render draw(content)}</BlockStack>
