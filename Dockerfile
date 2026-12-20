FROM python:3.11-slim

WORKDIR /app

# Install Python dependencies
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copy application code, training scripts, and frontend
COPY generate_data.py .
COPY train.py .
COPY api.py .
COPY index.html .
COPY models/ ./models/

# Train model inside the container to guarantee matching scikit-learn version
RUN mkdir -p data models && python generate_data.py && python train.py

EXPOSE 8000

CMD ["uvicorn", "api:app", "--host", "0.0.0.0", "--port", "8000"]
