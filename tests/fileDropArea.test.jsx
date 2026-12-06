import { fireEvent, render, screen } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import FileDropArea from '../frontend/src/components/ui/FileDropArea.jsx';

describe('file choice before import review', () => {
  it('keeps the native input focusable and sends picked and dropped files to the same review', () => {
    const onFile = vi.fn();
    render(
      <FileDropArea
        label="Choose registrations"
        help="Drop a CSV file here"
        accept=".csv"
        onFile={onFile}
      />
    );
    const picker = screen.getByLabelText('Choose registrations');
    picker.focus();
    expect(picker).toHaveFocus();
    expect(picker).toHaveAttribute('type', 'file');
    const file = new File(['division'], 'players.csv', { type: 'text/csv' });
    fireEvent.change(picker, { target: { files: [file] } });
    fireEvent.drop(screen.getByText('Drop a CSV file here'), { dataTransfer: { files: [file] } });
    expect(onFile.mock.calls).toEqual([[file], [file]]);
  });

  it('clears the prior choice and explains a multiple-file drop; a disabled chooser reads nothing', () => {
    const choose = vi.fn();
    const props = {
      label: 'Practice file',
      help: 'Drop one schedule',
      accept: '.csv',
      onFile: choose,
    };
    const view = render(<FileDropArea {...props} />);
    const drop = () =>
      fireEvent.drop(screen.getByText(props.help), {
        dataTransfer: { files: [new File([], 'a.csv'), new File([], 'b.csv')] },
      });
    drop();
    expect(screen.getByRole('alert')).toHaveTextContent('one file at a time');
    expect(choose.mock.calls).toEqual([[undefined]]);
    view.rerender(<FileDropArea {...props} disabled />);
    drop();
    expect(choose).toHaveBeenCalledTimes(1);
  });
});
