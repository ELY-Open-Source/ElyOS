# Small fixed models for VM tests that run elyd (TASKS.md D32): replies are not checked, only that they come.
{ pkgs }:
{
  chat = {
    name = "SmolLM2-135M-Instruct Q2_K";
    license = "Apache-2.0";
    file = pkgs.fetchurl {
      url = "https://huggingface.co/unsloth/SmolLM2-135M-Instruct-GGUF/resolve/9e6855bc4be717fca1ef21360a1db4b29d5c559a/SmolLM2-135M-Instruct-Q2_K.gguf";
      hash = "sha256-xT/mYmxxZev9jeXbIu3D9xm4E9oAHmYrxctFPyVAoHY=";
    };
  };
  embedding = {
    name = "all-MiniLM-L6-v2 Q8_0";
    license = "Apache-2.0";
    file = pkgs.fetchurl {
      url = "https://huggingface.co/second-state/All-MiniLM-L6-v2-Embedding-GGUF/resolve/544f204f2eaa2d71361ffc74d6df7170285b286a/all-MiniLM-L6-v2-Q8_0.gguf";
      hash = "sha256-JjIVw8rdbhZ0B0GnYkq0y7bI53doi9UzHs+/VoHC+O0=";
    };
    dim = 384;
  };
}
