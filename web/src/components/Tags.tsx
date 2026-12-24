import styles from './noteText.module.css'

export const Tags = ({ tags }: { tags?: string[] }) => tags?.length
  ? <span className={styles.tags} aria-label="Tags" role="group">{tags.map((tag) => <span key={tag}>#{tag}</span>)}</span> : null
