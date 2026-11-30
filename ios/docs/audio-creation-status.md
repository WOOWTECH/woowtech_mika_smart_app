# Audio creation status

The on-device `file_create` tool produces a bounded mono PCM WAV containing a simple synthesized instrumental rhythm. It supports a duration of up to 180 seconds, tempo from 60 to 180 BPM, and a fixed accent interval; it is not a text-to-music model and contains no voice or singing. Existing created-file cards expose system preview, save and share actions.

The voice settings screen also offers Chinese speech rendering using available system voices for Taiwan Mandarin, mainland Mandarin or Hong Kong Cantonese. It generates a temporary CAF file with play and share controls. Text is limited to 300 characters and 4,000 UTF-8 bytes; generated audio is limited to 90 seconds and 32 MiB of PCM payload. Users can cancel generation, which also stops when leaving the screen or the app becomes inactive. Availability and pronunciation depend on the installed system voice. This is spoken narration, not singing; it does not mix or duck music or import recordings, and it is separate from the conversation's `file_create` tool. The temporary file must be saved through the share menu to retain it.

Simulator builds and automated buffer tests do not establish physical playback, intelligibility, sharing, background behavior or device acceptance; those require separate verification. Remote native-chat audio attachment playback and sharing remain separate work.
