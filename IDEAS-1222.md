# Ideas for TTS, 22 December 2026

**What this rests on.** No complaints were gathered for TTS. Everything here comes from the code of main (a00bd6e), the
file of decisions and my own judgement of what a person listening every day would miss. Read whole: the app's Swift files
but for the updater and the icon, and the script's voices, languages, sentences, speech and sound. Not read by me: its
tables of numbers and cases, and the entries of `pronounce.json`. No voice was heard and nothing was run on a Mac, so
"how often" is a guess throughout.

**The thought behind the order.** The voices, the pauses and the window are settled. What is thin is the *place*: where
the reading starts, what moves it, what loses it. Reading along, proofreading by ear and coming back to a long text all
turn on it, and none of the first seven ideas adds a button or a setting.

## Drafted, each on its own branch from main

### 1. Play from Here: `draft/play-from-here`
- **Does:** reads from the sentence with the cursor (Edit menu, ⌘↩) or the one right-clicked.
- **Helps:** anyone with more than a page, every day. Now Play starts at the top and forward stops where the speech is ready, so a passage in the middle is reached only by waiting.
- **Costs:** about 45 lines; one menu item, shown in two places.
- **Could go wrong:** a jump far ahead waits a second or two, while the sentences being spoken finish.

### 2. An edit keeps the place: `draft/edit-and-go-on`
- **Does:** after a change in the text, Play goes on from the sentence heard last, which stays marked.
- **Helps:** whoever proofreads by ear, at every mistake found. Now one letter sends Play back to the top.
- **Costs:** about 45 lines; nothing in the window.
- **Could go wrong:** someone who edits and wants the top has to go back. Replace All loses the exact sentence.

### 3. The play key, headphones and Control Center: `draft/media-keys`
- **Does:** ⏯, a press on AirPods and Now Playing play, pause and jump 15 seconds.
- **Helps:** everyone who listens while doing something else, several times a day: no need to find the window to pause.
- **Costs:** a file of about 80 lines and Apple's MediaPlayer framework; nothing in the window.
- **Could go wrong:** TTS holds the key after a pause until its text changes, so Music may need a click first. Now Playing says only «TTS», never the file's name, since the lock screen shows it.

Taking 1 and 2 together gives two small conflicts: the same function `part(at:)` in both, and the lines beside it in
`togglePlay`. 3 joins either cleanly.

## Candidates, best first

### 4. A long text opens where you stopped
- **Does:** opening or pasting a text heard before marks the sentence where it was left, and Play goes on there.
- **Helps:** listeners to articles and books over days; perhaps weekly, but then it saves minutes.
- **Costs:** about 50 lines, nothing in the window. Kept: a fingerprint of the text (SHA-256) and a number, for the last twenty texts; never the text or its name.
- **Could go wrong:** "nothing kept" is your principle. The answer is that nobody can read a text or a title out of a fingerprint, but it can confirm that a text one already has was heard here. That is yours to weigh, so it is not drafted.

### 5. The length before Play
- **Does:** shows «0:00 / 12:40» as soon as the text is in, at the speed set.
- **Helps:** everyone, at every text: is this four minutes or forty? The speed slider then answers "and at 1.5×?".
- **Costs:** about 10 lines; the label is there already and says 0:00.
- **Could go wrong:** the first estimate rests on an average of characters a second and shifts by some percent once the voice speaks.

### 6. A PDF read without its page furniture
- **Does:** leaves out page numbers and running heads, and joins words and sentences broken across lines and pages.
- **Helps:** everyone who opens papers and scanned-in reports: on each page the voice now stops to read a number and a title.
- **Costs:** about 80 lines of pure logic, testable on Linux: lines that repeat at the top or bottom of three pages or more, numbers counting up.
- **Could go wrong:** a real line dropped. The rule must want repetition on most pages and never touch the middle of one.

### 7. The view stays where you scrolled
- **Does:** when you scroll away while it reads, the text no longer jumps back at each sentence; following starts again once the sentence is in view.
- **Helps:** whoever looks something up further on while listening; now and then, but it annoys each time.
- **Costs:** about 15 lines, nothing in the window; Preview and Books behave so.
- **Could go wrong:** someone scrolls by accident and thinks following is broken; back or forward 15 seconds should bring the view back.

### 8. Only changed sentences are spoken again
- **Does:** after an edit, a sentence whose words, voice and speed are the same keeps its sound.
- **Helps:** whoever fixes a word and saves the MP3 again: seconds instead of minutes on a long text.
- **Costs:** about 40 lines in Speech; none in the window.
- **Could go wrong:** the sound file on disk grows with the edits until the text is closed.

### 9. Say this word another way
- **Does:** right-click a word, «Pronounce…», type how it should sound, hear it, done; kept for every text.
- **Helps:** anyone whose texts repeat a name the voice gets wrong: at first often, later rarely.
- **Costs:** about 120 lines, a small sheet, and the person's own dictionary beside `pronounce.json`; the script already reads such a file for Russian.
- **Could go wrong:** clutter, and it needs an answer to how an entry is taken back. The one idea here that adds something to look after.

### 10. One sentence back, one sentence forward
- **Does:** ⌥← and ⌥→ go to the start of this sentence, the one before, the next.
- **Helps:** language learners and note takers, all the time; others never notice it.
- **Costs:** about 25 lines, two keys.
- **Could go wrong:** in the text those keys move by words, so they work only while the text has no cursor, as ← and → do now.

### 11. Chapters in the MP3
- **Does:** headings become chapters that podcast players show and jump between.
- **Helps:** whoever puts long texts on a phone; occasionally.
- **Costs:** about 100 lines (ID3 CHAP and CTOC, which have to be written by hand) and the importer must keep which lines were headings.
- **Could go wrong:** some players ignore them; no harm then.

### 12. Several files at once
- **Does:** dropping five files puts them in the window one after another, in Finder's order; now only the first is taken.
- **Helps:** occasionally. **Costs:** 20 lines. **Could go wrong:** the name for the MP3 is then the first file's.

### 13. The Dock says when a long save is done
- **Does:** the Dock icon shows the save's progress and bounces once at the end when another app is in front.
- **Helps:** at each long save. **Costs:** 30 lines, no permission asked. **Could go wrong:** nothing worse than a bounce nobody wanted.

### 14. Dialogue in a second voice
- **Does:** what stands in quotation marks or after a dialogue dash is read by the language's other voice.
- **Helps:** fiction. I know of no reader that does it. **Costs:** 60 lines, but it needs a way to turn it on, so it breaks the fewest-settings bound.
- **Could go wrong:** quotation marks are also used for titles and irony; a wrong switch of voice is worse than none.

## Left out on purpose
- **Reading the selection from other apps** by a hot key: turned down. A Services item would take the text without the clipboard, which answers the first half of the reason, but not the second, that macOS has Speak Selection itself.
- **Pitch, region names in the voice list, bundled samples:** turned down, and I have no new argument.
- **A sleep timer:** a control for something few need; pausing from headphones covers most of it.
- **Fetching web pages by address:** it would end "no network".
