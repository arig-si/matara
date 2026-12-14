<script lang="ts">
  import type { HTMLAttributes } from 'svelte/elements'
  import { cn } from '../../utils'
  import type { SanitizedHtml } from './types'

  interface Props extends HTMLAttributes<HTMLDivElement> {
    sanitizedHtml: SanitizedHtml
  }

  let { sanitizedHtml, class: className, ...rest }: Props = $props()
</script>

<div data-slot="prose" class={cn('prose-block min-w-0 text-body leading-relaxed wrap-anywhere', className)} {...rest}>
  {@html sanitizedHtml}
</div>

<style>
  .prose-block :global(> * + *) {
    margin-top: 0.75rem;
  }
  .prose-block :global(:is(h1, h2, h3, h4, h5, h6)) {
    font-weight: 700;
    line-height: 1.25;
    margin-top: 1.25rem;
  }
  .prose-block :global(:is(h1, h2, h3)) {
    font-size: 1.0625rem;
  }
  .prose-block :global(ul) {
    list-style: disc;
    padding-left: 1.25rem;
  }
  .prose-block :global(ol) {
    list-style: decimal;
    padding-left: 1.25rem;
  }
  .prose-block :global(li + li) {
    margin-top: 0.25rem;
  }
  .prose-block :global(a) {
    text-decoration: underline;
    text-decoration-color: var(--brand);
    text-decoration-thickness: 2px;
    text-underline-offset: 3px;
  }
  .prose-block :global(code) {
    font-family: var(--font-mono);
    font-size: 0.875em;
    background: var(--muted);
    border-radius: 4px;
    padding: 0.1em 0.3em;
  }
  .prose-block :global(pre) {
    background: var(--muted);
    border-radius: var(--radius-sm);
    padding: 0.75rem;
    overflow-x: auto;
  }
  .prose-block :global(pre code) {
    background: none;
    padding: 0;
  }
  .prose-block :global(blockquote) {
    border-left: 3px solid var(--border);
    color: var(--muted-foreground);
    padding-left: 0.75rem;
  }
  .prose-block :global(table) {
    display: block;
    overflow-x: auto;
    border-collapse: collapse;
  }
  .prose-block :global(:is(th, td)) {
    border: 1px solid var(--border);
    padding: 0.375rem 0.625rem;
    text-align: left;
  }
</style>
