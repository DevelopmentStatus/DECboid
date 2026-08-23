#include <windows.h>
#include <stdio.h>
#include "ttsapi.h"

VOID TTSCallbackRoutine(LONG lParam1, LONG lParam2, DWORD dwInstanceParam, UINT uiMsg)
{
    (VOID)lParam1; (VOID)lParam2; (VOID)dwInstanceParam; (VOID)uiMsg;
}

int main(int argc, char **argv)
{
    const char *text = (argc > 1) ? argv[1] : "Hello survivors.";
    const char *outFile = (argc > 2) ? argv[2] : "test.wav";

    LPTTS_HANDLE_T phTTS = NULL;
    MMRESULT mm;

    mm = TextToSpeechStartupEx(&phTTS, WAVE_MAPPER, REPORT_OPEN_ERROR, TTSCallbackRoutine, 0);
    if (mm != MMSYSERR_NOERROR) {
        fprintf(stderr, "TextToSpeechStartupEx failed: %u\n", mm);
        return 1;
    }

    mm = TextToSpeechOpenWaveOutFile(phTTS, (char *)outFile, WAVE_FORMAT_1M16);
    if (mm != MMSYSERR_NOERROR) {
        fprintf(stderr, "TextToSpeechOpenWaveOutFile failed: %u\n", mm);
        TextToSpeechShutdown(phTTS);
        return 1;
    }

    mm = TextToSpeechSpeak(phTTS, (char *)text, TTS_FORCE);
    if (mm != MMSYSERR_NOERROR) {
        fprintf(stderr, "TextToSpeechSpeak failed: %u\n", mm);
    }

    TextToSpeechSync(phTTS);
    TextToSpeechCloseWaveOutFile(phTTS);
    TextToSpeechShutdown(phTTS);

    printf("Wrote %s\n", outFile);
    return 0;
}
