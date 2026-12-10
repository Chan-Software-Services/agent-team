// The view.
/**
 * Shows each item.
 */
export function View({ items }: { items: string[] }) {
  return (
    <ul>
      {/* A comment inside JSX,
          over two lines. */}
      {items.map((item) => (
        <li key={item}>https://{item}</li>
      ))}
    </ul>
  );
}
