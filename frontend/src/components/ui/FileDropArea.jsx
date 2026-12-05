import { useId, useState } from 'react';

/** A single native file input handles the keyboard picker and a dropped file follows the same review path. */
export default function FileDropArea({
  label,
  accept,
  onFile,
  help,
  disabled = false,
  inputRef = undefined,
  beforeChoose = undefined,
  describedBy = undefined,
  children = undefined,
}) {
  const id = useId();
  const [dragging, setDragging] = useState(false);
  const [dropError, setDropError] = useState('');
  function choose(files) {
    if (disabled || beforeChoose?.() === false) return;
    setDropError('');
    if (files?.length > 1) {
      onFile(undefined);
      setDropError('Choose one file at a time.');
      return;
    }
    if (files?.length) onFile(files[0]);
  }
  return (
    <div
      className={`border-2 border-dashed rounded-xl p-4 text-center ${dragging ? 'border-border-highlight bg-bg-surface-hover' : 'border-border-subtle bg-bg-surface'}`}
      onDragOver={(event) => {
        event.preventDefault();
        if (!disabled) setDragging(true);
      }}
      onDragLeave={() => setDragging(false)}
      onDrop={(event) => {
        event.preventDefault();
        setDragging(false);
        choose(event.dataTransfer.files);
      }}
    >
      <p id={id + '-help'}>{help}</p>
      <label htmlFor={id} className="btn btn-secondary cursor-pointer focus-within:ring-2">
        {label}
        <input
          id={id}
          ref={inputRef}
          className="sr-only"
          type="file"
          accept={accept}
          disabled={disabled}
          aria-describedby={[id + '-help', describedBy].filter(Boolean).join(' ')}
          onClick={(event) => {
            if (beforeChoose?.() === false) event.preventDefault();
          }}
          onChange={(event) => {
            choose(event.target.files);
            event.target.value = '';
          }}
        />
      </label>
      {dropError && <p role="alert">{dropError}</p>}
      {children}
    </div>
  );
}
