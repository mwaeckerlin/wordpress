FROM python:3.12-slim
WORKDIR /tests
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt
RUN useradd --create-home tester && chown tester /tests
# the volume of the stack takes the owner of this directory when it is created
RUN install -d -o tester /state
COPY . .
USER tester
