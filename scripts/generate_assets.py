#!/usr/bin/env python3
"""Rebuild the complete app sound bank, including motion and room loops."""
from generate_mechanics import generate

if __name__ == "__main__":
    generate()
    print("sounds ok")
